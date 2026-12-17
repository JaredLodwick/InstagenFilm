import SwiftUI

// MARK: - Shared visual constants

private let darkMetallicGradient = LinearGradient(
    colors: [Color(white: 0.14), Color(white: 0.04)],
    startPoint: .top,
    endPoint: .bottom
)

// MARK: - DarkCircleButton

/// A circle button with dark metallic gradient, noise overlay, and liquid metal stroke.
/// Mirrors `GlassCircleButton` but with the dark metallic look instead of glass.
struct DarkCircleButton<Label: View>: View {
    var size: CGFloat = 56
    var strokeParameters: EffectParameters = PresetStyle.light.makeParameters()
    let action: () -> Void
    @ViewBuilder let label: () -> Label

    var body: some View {
        Button(action: action) {
            label()
                .frame(width: size, height: size)
        }
        .buttonStyle(.plain)
        .background(
            Circle()
                .fill(darkMetallicGradient)
        )
        .clipShape(Circle())
        .overlay { NoiseOverlay().clipShape(Circle()) }
        .overlay {
            LiquidMetalStroke(
                diameter: size,
                parameters: strokeParameters
            )
            .allowsHitTesting(false)
        }
        .contentShape(Circle())
    }
}

// MARK: - DarkCapsuleButton

/// A capsule button with dark metallic gradient, noise overlay, and liquid metal rect stroke.
/// Use `isFullWidth: true` to stretch across the available width.
struct DarkCapsuleButton<Label: View>: View {
    var height: CGFloat = 56
    var horizontalPadding: CGFloat = 16
    var isFullWidth: Bool = false
    var strokeParameters: EffectParameters = PresetStyle.light.makeParameters()
    let action: () -> Void
    @ViewBuilder let label: () -> Label

    var body: some View {
        Button(action: action) {
            label()
                .padding(.horizontal, horizontalPadding)
                .frame(height: height)
                .applyIf(isFullWidth) { $0.frame(maxWidth: .infinity) }
        }
        .buttonStyle(.plain)
        .background(
            Capsule()
                .fill(darkMetallicGradient)
        )
        .clipShape(Capsule())
        .overlay { NoiseOverlay().clipShape(Capsule()) }
        .overlay {
            GeometryReader { geo in
                LiquidMetalRectStroke(
                    width: geo.size.width,
                    height: geo.size.height,
                    cornerRadius: geo.size.height / 2,
                    parameters: strokeParameters
                )
            }
            .allowsHitTesting(false)
        }
        .contentShape(Capsule())
    }
}

// MARK: - Previews

#Preview("DarkCircleButton") {
    DarkCircleButton(action: {}) {
        Image(systemName: "arrow.right")
            .font(.system(size: 20, weight: .semibold))
            .foregroundStyle(.white)
    }
    .padding()
    .background(.black)
}

#Preview("DarkCapsuleButton") {
    VStack(spacing: 20) {
        DarkCapsuleButton(action: {}) {
            HStack(spacing: 8) {
                Image(systemName: "sparkles")
                    .font(.system(size: 20))
                Text("STYLE NAME")
                    .font(.system(size: 15, weight: .semibold))
            }
            .foregroundStyle(.white)
        }

        DarkCapsuleButton(isFullWidth: true, action: {}) {
            Text("Buy 50 shots")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(.white)
        }
    }
    .padding()
    .background(.black)
}

// MARK: - Conditional view modifier

extension View {
    /// Applies `transform` only when `condition` is true. (The original
    /// definition lived in a file removed by the film fork; this restores
    /// it next to its remaining user.)
    @ViewBuilder
    func applyIf<Transformed: View>(_ condition: Bool,
                                    transform: (Self) -> Transformed) -> some View {
        if condition {
            transform(self)
        } else {
            self
        }
    }
}
