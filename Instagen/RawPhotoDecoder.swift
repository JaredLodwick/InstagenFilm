//
//  RawPhotoDecoder.swift
//  Instagen
//
//  Phase 2 (film-sim fork): linearizes RAW captures for the film engine.
//
//  Turns DNG data (Bayer RAW or Apple ProRAW, as preserved on
//  `CapturedPhoto.rawImageData`) into a linear-light
//  `kCVPixelFormatType_64RGBAHalf` CVPixelBuffer - the input format
//  `FilmEngine.develop(pixelBuffer:stock:seed:progress:)` expects.
//
//  The decode is deliberately unflattering: as-shot white balance and
//  baseline exposure from the RAW metadata, no tone curve, no noise
//  reduction, no sharpening, no lens corrections. The film simulation
//  wants the sensor's data, not a picture of it.
//

import Foundation
import CoreImage
import CoreVideo

final class RawPhotoDecoder {

    /// Shared instance: a CIContext is expensive to create and safe to
    /// reuse across threads, so decodes should go through one decoder.
    static let shared = RawPhotoDecoder()

    private let context: CIContext

    init() {
        // Linear sRGB on both sides so rendered values are scene-linear.
        // (CIContext's default working space is already linear sRGB; this
        // pins it explicitly so a future default change can't sneak a
        // gamma curve into the "negative".)
        var options: [CIContextOption: Any] = [:]
        if let linear = CGColorSpace(name: CGColorSpace.linearSRGB) {
            options[.workingColorSpace] = linear
            options[.outputColorSpace] = linear
        }
        context = CIContext(options: options)
    }

    /// Decodes DNG data to a linear-light 64RGBAHalf pixel buffer.
    ///
    /// The buffer is at the RAW's full native resolution. Orientation:
    /// CIRAWFilter's output image is already in display orientation
    /// (verified on device 2026-12-15: a portrait shot with DNG EXIF
    /// orientation 6 decoded to an upright 3024x4032 buffer), and the
    /// render below preserves that - callers must NOT apply the EXIF
    /// orientation again (bug #1, docs/film-pipeline.md). Only the 2:3
    /// print crop remains for the develop step.
    ///
    /// - Returns: the pixel buffer, or nil on any failure (unreadable
    ///   data, unsupported RAW variant, allocation failure). Callers must
    ///   fall back to the processed-image path on nil.
    func decodeLinear(_ data: Data) -> CVPixelBuffer? {
        guard let filter = CIRAWFilter(imageData: data, identifierHint: nil) else {
            AppLogger.shared.log(.error, "FilmLab", "decode: CIRAWFilter could not be created for \(data.count) bytes")
            return nil
        }
        if let extent = filter.outputImage?.extent {
            AppLogger.shared.log(.info, "FilmLab", "decode: RAW output extent \(Int(extent.width))x\(Int(extent.height)) origin (\(Int(extent.origin.x)),\(Int(extent.origin.y)))")
        }

        // Neutral rendering. Everything is set before touching
        // outputImage; the filter computes lazily from these values.
        filter.isDraftModeEnabled = false   // full-quality decode, no baked adjustments
        filter.scaleFactor = 1.0            // full native resolution
        filter.exposure = 0                 // no EV shift; baseline exposure comes from the metadata
        filter.boostAmount = 0              // 0 = linear response, i.e. no tone curve
        filter.boostShadowAmount = 0
        // No `localToneMappingAmount` property exists on CIRAWFilter in
        // the iOS 26 SDK; set the underlying input key when the filter
        // exposes it, so local tone mapping stays off where supported.
        if filter.inputKeys.contains("inputLocalToneMappingAmount") {
            filter.setValue(0, forKey: "inputLocalToneMappingAmount")
        }
        filter.contrastAmount = 0
        filter.sharpnessAmount = 0
        filter.colorNoiseReductionAmount = 0
        filter.luminanceNoiseReductionAmount = 0
        filter.isLensCorrectionEnabled = false
        // White balance: neutralTemperature / neutralTint are deliberately
        // left unset, so the decoder uses the as-shot neutral point stored
        // in the RAW metadata.

        guard let image = filter.outputImage else { return nil }

        // Render the image's extent at the buffer's origin.
        let extent = image.extent.integral
        guard extent.width > 0, extent.height > 0 else { return nil }
        let normalized = extent.origin == .zero
            ? image
            : image.transformed(by: CGAffineTransform(translationX: -extent.origin.x,
                                                      y: -extent.origin.y))

        let attributes: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_64RGBAHalf,
            kCVPixelBufferWidthKey: Int(extent.width),
            kCVPixelBufferHeightKey: Int(extent.height),
            kCVPixelBufferMetalCompatibilityKey: true,
        ]
        var pixelBuffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(kCFAllocatorDefault,
                                         Int(extent.width), Int(extent.height),
                                         kCVPixelFormatType_64RGBAHalf,
                                         attributes as CFDictionary, &pixelBuffer)
        guard status == kCVReturnSuccess, let pixelBuffer = pixelBuffer else {
            return nil
        }

        context.render(normalized, to: pixelBuffer)
        return pixelBuffer
    }
}
