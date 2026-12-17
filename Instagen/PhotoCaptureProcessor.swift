//
//  PhotoCaptureProcessor.swift
//  Instagen
//
//  Created by Assistant on 9/15/25.
//
//  Phase 2 (film-sim fork): when a capture includes a RAW photo, the DNG
//  data is preserved on `CapturedPhoto.rawImageData` alongside the usual
//  processed preview image. Processed-only captures are unchanged.
//

import Foundation
import AVFoundation
import UIKit

struct CapturedPhoto {
    let image: UIImage
    let depthData: AVDepthData?
    /// DNG file data for the RAW companion photo, when the capture settings
    /// requested RAW (see `CameraEngine.capturePhoto()`). This is the
    /// full-sensor, un-cropped capture: the 2:3 viewfinder crop is applied
    /// to `image` only and becomes a print crop after development.
    /// `nil` for processed-only captures.
    let rawImageData: Data?
    /// One-line capture-settings record built by
    /// `CameraEngine.capturePhoto()` (HDR toggle state, quality
    /// prioritization, requested RAW pixel format), carried through
    /// so the development queue can write it into the shot's
    /// diagnostics verbatim. `nil` for captures assembled anywhere
    /// else (including this processor's internal processed-photo
    /// buffer, which is never delivered as-is).
    let captureDiagnostics: String?
    /// Apple's processed photo exactly as delivered
    /// (`fileDataRepresentation()` bytes: full sensor frame,
    /// uncropped, Apple's full auto brightness/contrast/colour
    /// rendering). `image` is decoded from these same bytes, but
    /// CameraEngine crops `image` to the 2:3 preview before the
    /// hand-off - these bytes are the only un-cropped record of the
    /// "normal photo", and the development queue persists them for
    /// RAW shots as the shot's normal photo (see FilmShot's
    /// `normalPhotoFilename`). `nil` for captures assembled anywhere
    /// else.
    let processedImageData: Data?

    // Explicit initializer (rather than the synthesized memberwise
    // one) so the defaulted diagnostics field is unambiguous at
    // every construction site.
    init(image: UIImage, depthData: AVDepthData?, rawImageData: Data?,
         captureDiagnostics: String? = nil, processedImageData: Data? = nil) {
        self.image = image
        self.depthData = depthData
        self.rawImageData = rawImageData
        self.captureDiagnostics = captureDiagnostics
        self.processedImageData = processedImageData
    }
}

/// Simple helper delegate to handle AVCapturePhoto capture callbacks.
/// Retain an instance of this class until capture completes to avoid deallocation.
final class PhotoCaptureProcessor: NSObject, AVCapturePhotoCaptureDelegate {

    // Optional hooks for UI animations or diagnostics
    private let willCapturePhoto: (() -> Void)?
    private let completion: (Result<CapturedPhoto, Error>) -> Void
    /// Capture-settings record supplied by CameraEngine, attached
    /// verbatim to the delivered CapturedPhoto (see CapturedPhoto).
    private let captureDiagnostics: String?

    // RAW captures deliver two photos (the RAW photo and its processed
    // companion) through separate didFinishProcessingPhoto calls, in no
    // guaranteed order. Buffer both and complete exactly once, when the
    // processed photo and - if one was requested - the RAW photo have
    // both arrived.
    private var expectsRawPhoto = false
    private var rawImageData: Data?
    private var processedPhoto: CapturedPhoto?
    /// The processed photo's delivered bytes, buffered alongside
    /// `processedPhoto` so the assembled CapturedPhoto can carry
    /// them as `processedImageData` (the un-cropped normal photo).
    private var processedPhotoData: Data?
    private var didComplete = false

    init(
        willCapturePhoto: (() -> Void)? = nil,
        captureDiagnostics: String? = nil,
        completion: @escaping (Result<CapturedPhoto, Error>) -> Void
    ) {
        self.willCapturePhoto = willCapturePhoto
        self.captureDiagnostics = captureDiagnostics
        self.completion = completion
        super.init()
    }

    private func completeOnce(_ result: Result<CapturedPhoto, Error>) {
        guard !didComplete else { return }
        didComplete = true
        completion(result)
    }

    /// Completes with the buffered processed photo once its RAW companion
    /// has also arrived (or immediately when no RAW photo was requested).
    private func deliverProcessedPhotoIfReady() {
        guard let processed = processedPhoto else { return }
        if expectsRawPhoto && rawImageData == nil {
            // Still waiting for the RAW delivery.
            return
        }
        // Capture-path instrumentation: the assembled delivery, in
        // one line - whether the RAW companion actually arrived.
        AppLogger.shared.log(.info, "Camera", "capture assembled: rawPresent=\(rawImageData != nil) rawBytes=\(rawImageData?.count ?? 0) expectsRaw=\(expectsRawPhoto)")
        completeOnce(.success(CapturedPhoto(
            image: processed.image,
            depthData: processed.depthData,
            rawImageData: rawImageData,
            captureDiagnostics: captureDiagnostics,
            processedImageData: processedPhotoData
        )))
    }

    // MARK: - AVCapturePhotoCaptureDelegate

    func photoOutput(_ output: AVCapturePhotoOutput,
                     willBeginCaptureFor resolvedSettings: AVCaptureResolvedPhotoSettings) {
        // Non-zero RAW photo dimensions mean a RAW photo will be
        // delivered alongside the processed one for this capture.
        // (AVCaptureResolvedPhotoSettings has no rawPhotoPixelFormatType
        // in the iOS 26 SDK; rawPhotoDimensions is the supported signal.)
        expectsRawPhoto = resolvedSettings.rawPhotoDimensions.width > 0
        willCapturePhoto?()
    }

    func photoOutput(_ output: AVCapturePhotoOutput,
                     didFinishProcessingPhoto photo: AVCapturePhoto,
                     error: Error?) {
        if let error = error {
            completeOnce(.failure(error))
            return
        }

        // RAW photo: preserve the DNG data untouched. It is not decoded
        // here - linearization is RawPhotoDecoder's job, at develop time.
        if photo.isRawPhoto {
            rawImageData = photo.fileDataRepresentation()
            AppLogger.shared.log(.info, "Camera", "capture delivery: RAW photo, \(rawImageData?.count ?? 0) bytes\(rawImageData == nil ? " (nil data)" : "")")
            deliverProcessedPhotoIfReady()
            return
        }

        // Prefer fileDataRepresentation for full-quality data (HEIC/JPEG depending on settings)
        guard let data = photo.fileDataRepresentation() else {
            let err = NSError(domain: "PhotoCaptureProcessor",
                              code: -1,
                              userInfo: [NSLocalizedDescriptionKey: "No photo data"])
            completeOnce(.failure(err))
            return
        }

        AppLogger.shared.log(.info, "Camera", "capture delivery: processed photo, \(data.count) bytes")
        processedPhotoData = data

        // Decode to UIImage. Orientation should be embedded in the data.
        guard let image = UIImage(data: data) else {
            let err = NSError(domain: "PhotoCaptureProcessor",
                              code: -2,
                              userInfo: [NSLocalizedDescriptionKey: "Failed to decode image"])
            completeOnce(.failure(err))
            return
        }

        let depthData = photo.depthData?.converting(toDepthDataType: kCVPixelFormatType_DisparityFloat32)
        processedPhoto = CapturedPhoto(image: image, depthData: depthData, rawImageData: nil)
        deliverProcessedPhotoIfReady()
    }

    func photoOutput(_ output: AVCapturePhotoOutput,
                     didFinishCaptureFor resolvedSettings: AVCaptureResolvedPhotoSettings,
                     error: Error?) {
        // If the pipeline reports an error only at the end, surface it.
        if let error = error {
            completeOnce(.failure(error))
            return
        }
        // Defensive: if the processed photo arrived but its RAW companion
        // never did, deliver what we have rather than leaving the capture
        // hanging. (Normally deliverProcessedPhotoIfReady() has already
        // completed by now and this is a no-op.)
        if let processed = processedPhoto {
            completeOnce(.success(CapturedPhoto(
                image: processed.image,
                depthData: processed.depthData,
                rawImageData: rawImageData,
                captureDiagnostics: captureDiagnostics,
                processedImageData: processedPhotoData
            )))
        }
        // Otherwise, nothing to do here; completion is already called in didFinishProcessingPhoto.
    }
}
