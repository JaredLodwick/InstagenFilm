//
//  ViewfinderLayerSampler.swift
//  Instagen
//
//  The viewfinder's visual layers (the Layers menu):
//  focus peaking and the live depth map. One sampler
//  owns both feeds, each on its own capture output in
//  CameraEngine, following the histogram's pattern -
//  the outputs are added once at session configuration
//  and their connections stay disabled until a layer is
//  turned on, so an off layer delivers no frames and
//  costs nothing, and a toggle never reconfigures the
//  session or the photo output (RAW capture is
//  untouched by design).
//
//  Peaking reads the BGRA video feed: half-scale, an
//  edge pass, a hard threshold, and the survivors
//  become a green mask (Jared first specced white, then
//  switched to Halide-style green for visibility, Dec 20) that the
//  screen composites over the live view. The depth map
//  renders the depth output's buffer as grayscale -
//  near bright, far dark, invalid black. The two
//  layers are mutually exclusive; the engine's layer
//  mode admits one at a time.
//

import AVFoundation
import CoreImage
import CoreVideo
import UIKit

enum ViewfinderLayer {
    case off
    case peaking
    case depth
}

final class ViewfinderLayerSampler: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureDepthDataOutputDelegate {
    let queue = DispatchQueue(label: "film.layers")
    var onPeakingImage: ((CGImage) -> Void)?
    var onDepthImage: ((CGImage) -> Void)?
    var peakingEnabled = false
    var depthEnabled = false
    /// The feed's display orientation, supplied by the
    /// engine per frame: the video rotation angle the
    /// preview uses, and whether the front camera is
    /// live (its feed mirrors). The raw buffers arrive
    /// in sensor orientation; the published images are
    /// baked upright so the screen can lay them over
    /// the preview as-is.
    var orientationProvider: (() -> (angle: CGFloat, mirrored: Bool))?

    private let ciContext = CIContext(options: [.useSoftwareRenderer: false])
    private var lastPeakingAt: CFAbsoluteTime = 0
    private var lastDepthAt: CFAbsoluteTime = 0
    private var peakingFrameCount = 0
    private var depthFrameCount = 0

    /// Map the preview's rotation angle (+ mirroring) to
    /// the EXIF orientation that makes a raw buffer
    /// upright: angle 90 is portrait's rotate-90-CW
    /// (.right), and so on around the compass.
    private func exifOrientation() -> Int32 {
        let (angle, mirrored) = orientationProvider?() ?? (90, false)
        let orientation: CGImagePropertyOrientation
        switch (angle, mirrored) {
        case (0, false): orientation = .up
        case (0, true): orientation = .upMirrored
        case (180, false): orientation = .down
        case (180, true): orientation = .downMirrored
        case (270, false): orientation = .left
        case (270, true): orientation = .leftMirrored
        case (_, true): orientation = .rightMirrored
        default: orientation = .right
        }
        // CGImagePropertyOrientation's raw value is
        // UInt32; the CIImage API wants Int32 (the EXIF
        // values are 1-8, so the bit pattern is the value).
        return Int32(bitPattern: orientation.rawValue)
    }

    /// Render an oriented CIImage to a CGImage with its
    /// extent normalized to the origin.
    private func render(_ image: CIImage) -> CGImage? {
        let extent = image.extent
        guard extent.width > 1, extent.height > 1 else { return nil }
        let normalized = image.transformed(by: CGAffineTransform(translationX: -extent.origin.x, y: -extent.origin.y))
        return ciContext.createCGImage(normalized, from: normalized.extent)
    }

    // MARK: Focus peaking (video feed)

    func captureOutput(_ output: AVCaptureOutput,
                       didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        guard peakingEnabled else { return }
        let now = CFAbsoluteTimeGetCurrent()
        guard now - lastPeakingAt >= 0.05 else { return }  // ~20 Hz is plenty for a focus aid
        lastPeakingAt = now
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }

        // Upright, at the buffer's own resolution. An
        // earlier cut processed at half scale to save
        // GPU; the averaging erased exactly the fine
        // texture edges peaking exists to show (measured
        // against Halide on the same scene, Dec 20).
        let frame = CIImage(cvPixelBuffer: pixelBuffer)
            .oriented(forExifOrientation: exifOrientation())

        guard let edges = CIFilter(name: "CIEdges", parameters: [
            kCIInputImageKey: frame,
            kCIInputIntensityKey: 1.0
        ])?.outputImage else { return }

        // Threshold: (strength - 0.02) * 8, clamped by
        // the render - the floor sits at the sensor
        // noise and full strength arrives at 0.145, so
        // texture-level edges (carpet grain, fabric)
        // register, not just screen-bright steps. The
        // first cuts were far too strict: *8 - 3.2 let
        // nothing through, and (e - 0.05) * 4 left real
        // edges at a fraction of full alpha.
        guard let thresholded = CIFilter(name: "CIColorMatrix", parameters: [
            kCIInputImageKey: edges,
            "inputRVector": CIVector(x: 8, y: 0, z: 0, w: 0),
            "inputGVector": CIVector(x: 0, y: 8, z: 0, w: 0),
            "inputBVector": CIVector(x: 0, y: 0, z: 8, w: 0),
            "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
            "inputBiasVector": CIVector(x: -0.16, y: -0.16, z: -0.16, w: 0)
        ])?.outputImage else { return }

        // Thicken: a one-pixel line at preview scale is
        // nearly invisible, which is how the working
        // build still read as broken. A small morphology
        // maximum spreads the strength to a ~4px line.
        guard let thickened = CIFilter(name: "CIMorphologyMaximum", parameters: [
            kCIInputImageKey: thresholded,
            "inputRadius": 2.0
        ])?.outputImage else { return }

        // Blend green over transparency through the
        // thresholded strength. CIBlendWithMask reads
        // the mask's LUMINANCE, not its alpha (measured
        // Dec 20: a strength-in-alpha mask has black RGB
        // and blended to clear everywhere, max alpha 0,
        // while the raw edges maxed at 198/255) - so the
        // thresholded image itself, strength in RGB, is
        // the mask.
        guard let mask = CIFilter(name: "CIBlendWithMask", parameters: [
            kCIInputImageKey: CIImage(color: CIColor(red: 0, green: 1, blue: 0)).cropped(to: frame.extent),
            kCIInputBackgroundImageKey: CIImage(color: .clear).cropped(to: frame.extent),
            kCIInputMaskImageKey: thickened
        ])?.outputImage else { return }

        if let cgImage = render(mask) {
            onPeakingImage?(cgImage)
            peakingFrameCount += 1
            if peakingFrameCount == 1 {
                AppLogger.shared.log(.info, "Layers", "peaking: first frame processed, mask \(cgImage.width)x\(cgImage.height)")
            }
            if peakingFrameCount % 60 == 0 {
                // What did the threshold let through, and
                // what did CIEdges emit in the first place?
                // Scan small renders of both: the mask's max
                // alpha and the raw edges' max value.
                var maxAlpha: UInt8 = 0
                let probe = mask.transformed(by: CGAffineTransform(scaleX: 0.5, y: 0.5))
                if let small = render(probe),
                   let data = small.dataProvider?.data,
                   let bytes = CFDataGetBytePtr(data) {
                    let count = CFDataGetLength(data) / 4
                    for i in 0..<count {
                        maxAlpha = max(maxAlpha, bytes[i * 4 + 3])
                    }
                }
                var maxEdge: UInt8 = 0
                let edgeProbe = edges.transformed(by: CGAffineTransform(scaleX: 0.5, y: 0.5))
                if let small = render(edgeProbe),
                   let data = small.dataProvider?.data,
                   let bytes = CFDataGetBytePtr(data) {
                    let count = CFDataGetLength(data) / 4
                    for i in 0..<count {
                        maxEdge = max(maxEdge, bytes[i * 4])
                    }
                }
                AppLogger.shared.log(.info, "Layers", "peaking: frame \(peakingFrameCount), edges max=\(maxEdge), mask max alpha=\(maxAlpha)")
            }
        }
    }

    // MARK: Depth map (depth feed)

    func depthDataOutput(_ output: AVCaptureDepthDataOutput,
                         didOutput depthData: AVDepthData,
                         timestamp: CMTime,
                         connection: AVCaptureConnection) {
        guard depthEnabled else { return }
        let now = CFAbsoluteTimeGetCurrent()
        guard now - lastDepthAt >= 0.05 else { return }
        lastDepthAt = now

        // Work in Float32 depth (metres) whatever the
        // format delivered - converting also turns
        // disparity into true depth.
        let converted = depthData.depthDataType == kCVPixelFormatType_DepthFloat32
            ? depthData
            : depthData.converting(toDepthDataType: kCVPixelFormatType_DepthFloat32)
        let map = converted.depthDataMap
        let width = CVPixelBufferGetWidth(map)
        let height = CVPixelBufferGetHeight(map)
        guard width > 0, height > 0 else { return }

        CVPixelBufferLockBaseAddress(map, .readOnly)
        guard let base = CVPixelBufferGetBaseAddress(map) else {
            CVPixelBufferUnlockBaseAddress(map, .readOnly)
            return
        }
        let bytesPerRow = CVPixelBufferGetBytesPerRow(map)
        let floats = base.assumingMemoryBound(to: Float32.self)

        // Grayscale: 0.25 m and nearer is white, 6 m and
        // beyond is black, invalid readings are black.
        var gray = [UInt8](repeating: 0, count: width * height)
        let near: Float32 = 0.25
        let far: Float32 = 6.0
        for row in 0..<height {
            let rowFloats = floats + (row * bytesPerRow) / MemoryLayout<Float32>.size
            for col in 0..<width {
                let d = rowFloats[col]
                guard d.isFinite, d > 0 else { continue }
                let t = min(max((d - near) / (far - near), 0), 1)
                gray[row * width + col] = UInt8((1 - t) * 255)
            }
        }
        CVPixelBufferUnlockBaseAddress(map, .readOnly)

        guard let provider = CGDataProvider(data: Data(gray) as CFData),
              let rawImage = CGImage(width: width,
                                     height: height,
                                     bitsPerComponent: 8,
                                     bitsPerPixel: 8,
                                     bytesPerRow: width,
                                     space: CGColorSpaceCreateDeviceGray(),
                                     bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                                     provider: provider,
                                     decode: nil,
                                     shouldInterpolate: false,
                                     intent: .defaultIntent) else { return }

        depthFrameCount += 1
        if depthFrameCount == 1 {
            AppLogger.shared.log(.info, "Layers", "depth: first frame, map \(width)x\(height) type=\(converted.depthDataType)")
        }
        // Bake the display orientation in, same as the
        // peaking path, so the screen overlays it as-is.
        let oriented = CIImage(cgImage: rawImage).oriented(forExifOrientation: exifOrientation())
        if let cgImage = render(oriented) {
            onDepthImage?(cgImage)
        }
    }
}
