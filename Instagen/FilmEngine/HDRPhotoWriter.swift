import CoreImage
import CoreVideo
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Writes a developed print's HDR master: one HEIC whose base
/// image is the SDR print itself (same values the SDR JPEG
/// carries, explicitly tagged sRGB) plus an ISO 21496-1 gain
/// map, so Photos and other HDR-aware viewers can push the
/// highlights the gain marks past SDR white on an EDR display
/// while every other viewer sees exactly today's print.
///
/// The gain map is the engine's float gain buffer (see
/// printGainMap in FilmKernels.metal), downsampled 4x4 in log
/// space to a quarter-resolution 8-bit map - the log average
/// keeps the map smooth across grain, and a quarter-res map is
/// what phone HDR photos ship. Stored values are
/// log2(gain) / log2(maxGain) in [0, 1], per the ISO spec's
/// metadata written alongside (GainMapMin 0, GainMapMax
/// log2(maxGain), Gamma 1, offsets 0).
///
/// Every failure returns `succeeded == false` with a reason;
/// nothing here throws, and the caller treats any failure as
/// "SDR print only" - HDR never blocks or fails a develop.
///
/// API notes (iOS 26 SDK): the manual ISO gain map attach via
/// CGImageDestinationAddAuxiliaryDataInfo with
/// kCGImageAuxiliaryDataTypeISOGainMap (iOS 18+) is used rather
/// than ImageIO's kCGImageDestinationEncodeToISOGainmap encode
/// request, because the encode request derives its own SDR
/// base from an HDR source image - this writer's contract is
/// that the base is the existing print, bit for bit. The aux
/// data block must be exactly width * height bytes at
/// BytesPerRow == width (a mismatched layout is an ImageIO
/// memory-safety hazard on iOS <= 26), so the map is packed
/// tight with no row padding.
public enum HDRPhotoWriter {

    public struct Result {
        public let succeeded: Bool
        /// File size on success; the failure reason otherwise.
        public let detail: String
    }

    /// Renders the base with values untouched (null working
    /// space, like DevelopmentQueue's passthrough context) but
    /// tagged sRGB on output, so gain map decoders interpret the
    /// base in the space the reconstruction math assumes.
    private static let baseContext = CIContext(options: [
        .workingColorSpace: NSNull(),
        .outputColorSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
    ])

    /// Encode the HDR HEIC at `url`. `maxGain` must match the
    /// cap the engine's gain pass applied (FilmEngine's
    /// hdrMaxGain, 4.0): it is both the normalisation divisor
    /// for the stored map and the declared GainMapMax.
    public static func writeHEIC(printBuffer: CVPixelBuffer,
                                 gainBuffer: CVPixelBuffer,
                                 maxGain: Float,
                                 to url: URL) -> Result {
        let baseImage = CIImage(cvPixelBuffer: printBuffer)
        // RGBX8: the print is opaque; an alpha-bearing CGImage makes
        // ImageIO warn (and double decode memory) for nothing.
        guard let base = baseContext.createCGImage(
            baseImage, from: baseImage.extent, format: .RGBX8,
            colorSpace: CGColorSpace(name: CGColorSpace.sRGB)) else {
            return Result(succeeded: false, detail: "base CGImage creation failed")
        }
        guard let map = downsampledGainMap(gainBuffer, maxGain: maxGain) else {
            return Result(succeeded: false, detail: "gain buffer unreadable")
        }
        guard let metadata = isoGainMapMetadata(maxGain: maxGain) else {
            return Result(succeeded: false, detail: "gain map metadata creation failed")
        }
        let auxInfo: [String: Any] = [
            kCGImageAuxiliaryDataInfoData as String: map.data,
            kCGImageAuxiliaryDataInfoDataDescription as String: [
                "Width": map.width,
                "Height": map.height,
                "BytesPerRow": map.width,
                "PixelFormat": kCVPixelFormatType_OneComponent8,
            ],
            kCGImageAuxiliaryDataInfoMetadata as String: metadata,
        ]
        guard let destination = CGImageDestinationCreateWithURL(
            url as CFURL, UTType.heic.identifier as CFString, 1, nil) else {
            return Result(succeeded: false, detail: "HEIC destination unavailable")
        }
        CGImageDestinationAddImage(destination, base, [
            kCGImageDestinationLossyCompressionQuality: 0.92,
        ] as CFDictionary)
        // Returns Void in the current SDK (older overlays returned
        // Bool); a rejected attach is caught by the re-read
        // verification below, which removes a mapless file.
        CGImageDestinationAddAuxiliaryDataInfo(
            destination, kCGImageAuxiliaryDataTypeISOGainMap,
            auxInfo as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            return Result(succeeded: false, detail: "HEIC finalize failed")
        }
        // Verify the written file really carries a gain map a
        // reader can find; a file that lost its map in the
        // encode is worse than no file (it would pose as the HDR
        // master in the roll), so it is removed and reported.
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            return Result(succeeded: false, detail: "written file unreadable")
        }
        let iso = CGImageSourceCopyAuxiliaryDataInfoAtIndex(
            source, 0, kCGImageAuxiliaryDataTypeISOGainMap)
        let apple = CGImageSourceCopyAuxiliaryDataInfoAtIndex(
            source, 0, kCGImageAuxiliaryDataTypeHDRGainMap)
        guard iso != nil || apple != nil else {
            try? FileManager.default.removeItem(at: url)
            return Result(succeeded: false,
                          detail: "verification failed: no gain map in written file")
        }
        let bytes = (try? FileManager.default
            .attributesOfItem(atPath: url.path))?[.size] as? Int ?? 0
        return Result(succeeded: true,
                      detail: "\(bytes) bytes, \(iso != nil ? "ISO" : "Apple") gain map verified")
    }

    /// 4x4 log-space (geometric mean) downsample of the float
    /// gain buffer to an 8-bit single-component map, packed
    /// tight: exactly width * height bytes, no row padding.
    private static func downsampledGainMap(_ buffer: CVPixelBuffer,
                                           maxGain: Float)
        -> (data: Data, width: Int, height: Int)? {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        let width = CVPixelBufferGetWidth(buffer)
        let height = CVPixelBufferGetHeight(buffer)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)
        guard width > 0, height > 0, maxGain > 1 else { return nil }
        let outWidth = max(1, width / 4)
        let outHeight = max(1, height / 4)
        let logMax = log2(maxGain)
        var bytes = [UInt8](repeating: 0, count: outWidth * outHeight)
        for outY in 0..<outHeight {
            for outX in 0..<outWidth {
                var sum: Float = 0
                var count: Float = 0
                for dy in 0..<4 {
                    let y = outY * 4 + dy
                    if y >= height { break }
                    let row = base.advanced(by: y * bytesPerRow)
                        .assumingMemoryBound(to: UInt16.self)
                    for dx in 0..<4 {
                        let x = outX * 4 + dx
                        if x >= width { break }
                        let gain = Float(Float16(bitPattern: row[x * 4]))
                        sum += log2(max(gain, 1))
                        count += 1
                    }
                }
                let normalized = count > 0 ? (sum / count) / logMax : 0
                bytes[outY * outWidth + outX] = UInt8(
                    clamping: Int((normalized * 255).rounded()))
            }
        }
        return (Data(bytes), outWidth, outHeight)
    }

    /// ISO 21496-1 gain map parameters in the Adobe hdrgm XMP
    /// namespace, as ImageIO expects them for the ISO aux type.
    private static func isoGainMapMetadata(maxGain: Float) -> CGImageMetadata? {
        let namespace = "http://ns.adobe.com/hdr-gain-map/1.0/" as CFString
        let prefix = "hdrgm" as CFString
        let metadata = CGImageMetadataCreateMutable()
        guard CGImageMetadataRegisterNamespaceForPrefix(
            metadata, namespace, prefix, nil) else { return nil }
        func set(_ name: String, _ value: String) -> Bool {
            guard let tag = CGImageMetadataTagCreate(
                namespace, prefix, name as CFString,
                .string, value as CFString) else { return false }
            return CGImageMetadataSetTagWithPath(
                metadata, nil, "hdrgm:\(name)" as CFString, tag)
        }
        guard set("Version", "1.0"),
              set("GainMapMin", "0.0"),
              set("GainMapMax", String(log2(maxGain))),
              set("Gamma", "1.0"),
              set("BaseOffset", "0.0"),
              set("AlternateOffset", "0.0") else { return nil }
        return metadata
    }
}
