import SwiftUI

/// Lightweight monochrome noise texture overlay for buttons.
/// Uses a pre-rendered CGImage for minimal GPU cost.
struct NoiseOverlay: View {
    var opacity: Double = 0.06

    // 128x128 grayscale noise, generated once and shared across all instances
    private static let noiseImage: CGImage? = {
        let size = 128
        var data = Data(count: size * size)
        data.withUnsafeMutableBytes { buffer in
            guard let ptr = buffer.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
            for i in 0..<size * size {
                ptr[i] = UInt8.random(in: 0...255)
            }
        }
        let colorSpace = CGColorSpaceCreateDeviceGray()
        return data.withUnsafeBytes { buffer -> CGImage? in
            guard let ptr = buffer.baseAddress else { return nil }
            guard let provider = CGDataProvider(data: data as CFData) else { return nil }
            return CGImage(
                width: size,
                height: size,
                bitsPerComponent: 8,
                bitsPerPixel: 8,
                bytesPerRow: size,
                space: colorSpace,
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                provider: provider,
                decode: nil,
                shouldInterpolate: false,
                intent: .defaultIntent
            )
        }
    }()

    var body: some View {
        if let cgImage = Self.noiseImage {
            Image(decorative: cgImage, scale: 1)
                .resizable()
                .opacity(opacity)
                .blendMode(.overlay)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}
