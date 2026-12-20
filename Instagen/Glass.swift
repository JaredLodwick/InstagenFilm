import SwiftUI

// MARK: - Liquid Glass integration with iOS 26 primary path and pre‑iOS 26 fallback

// Preset tint levels used by the app’s glass look.
// Customize here to change global tones in one place.
// - .clear: no tint (fully clear glass, matches Apple’s `.buttonStyle(.glass)` sample).
// - .dim20: 20% black underlay for slightly darker glass.
// - .dark40: 40% black underlay for a darker glass.
// - .destructiveRed: red-tinted glass for destructive actions (e.g., “Log out”).
public enum GlassTintLevel: Equatable {
    case clear
    case dim20
    case dark40
    case destructiveRed

    // You can add your own custom tints by adding new cases and updating the
    // two resolution helpers below:
    // - resolvedTintForSystem() for iOS 26+ Liquid Glass (Color? nil means fully clear)
    // - resolvedFallbackTintOpacity() for pre‑iOS 26 material approximation
}

// Resolve the tint color for iOS 26+ Liquid Glass.
// Returning nil means "no tint" (fully clear glass).
@usableFromInline
func resolvedTintForSystem(_ level: GlassTintLevel) -> Color? {
    switch level {
    case .clear:
        return nil
    case .dim20:
        return Color.black.opacity(0.20)
    case .dark40:
        return Color.black.opacity(0.40)
    case .destructiveRed:
        // You can tweak the alpha here to taste; .regular.tint will blend it into the glass.
        return Color.red.opacity(0.45)
    }
}

// Resolve the fallback underlay tint (pre‑iOS 26), which is drawn as a fill under .ultraThinMaterial.
@usableFromInline
func resolvedFallbackTintOpacity(_ level: GlassTintLevel) -> Color? {
    switch level {
    case .clear:
        return nil
    case .dim20:
        return Color.black.opacity(0.20)
    case .dark40:
        return Color.black.opacity(0.40)
    case .destructiveRed:
        return Color.red.opacity(0.45)
    }
}

// A lightweight container used where GlassEffectContainer was referenced.
// On iOS 26+ it simply serves as a semantic container for system Liquid Glass morphing.
// On older OS versions this is just a pass‑through container.
@usableFromInline
struct GlassEffectContainer<Content: View>: View {
    @usableFromInline @ViewBuilder var content: () -> Content

    @inlinable
    init(@ViewBuilder content: @escaping () -> Content) {
        self.content = content
    }

    @usableFromInline
    var body: some View { content() }
}

// A compatibility modifier so `.glassEffect(...)` compiles and uses native Liquid Glass on iOS 26+.
// On earlier OS versions we fall back to an ultraThinMaterial approximation.
extension View {
    @ViewBuilder
    func glassEffect<S: InsettableShape>(_ tint: Color? = nil, in shape: S) -> some View {
        if #available(iOS 26.0, *) {
            if let tint {
                self.glassEffect(.regular.tint(tint), in: shape)
            } else {
                self.glassEffect(.regular, in: shape)
            }
        } else {
            ZStack {
                shape.fill(.ultraThinMaterial)
                if let tint {
                    shape.fill(tint) // opacity already baked into tint
                }
                shape
                    .stroke(Color.white.opacity(0.10), lineWidth: 0.6)
                    .overlay(
                        shape
                            .stroke(Color.white.opacity(0.20), lineWidth: 1.0)
                            .blendMode(.screen)
                    )
                self
            }
            .compositingGroup()
            .clipShape(shape)
        }
    }

    // Convenience: default Liquid Glass without specifying a shape (system default is Capsule).
    @ViewBuilder
    func glassEffect(_ tint: Color? = nil) -> some View {
        if #available(iOS 26.0, *) {
            if let tint {
                self.glassEffect(.regular.tint(tint))
            } else {
                self.glassEffect()
            }
        } else {
            self.glassEffect(tint, in: Capsule())
        }
    }
}

// MARK: - Preset helpers

public extension View {
    // Apply a glass background with a preset tint level into a given shape.
    // Use this for non-button content where you want glass behind content.
    func glassBackground<S: InsettableShape>(level: GlassTintLevel, in shape: S) -> some View {
        let sysTint = resolvedTintForSystem(level)
        let fallbackTint = resolvedFallbackTintOpacity(level)
        return background(
            Group {
                if #available(iOS 26.0, *) {
                    GlassEffectContainer { Color.clear }
                        .glassEffect(sysTint, in: shape)
                } else {
                    ZStack {
                        shape.fill(.ultraThinMaterial)
                        if let fallbackTint { shape.fill(fallbackTint) }
                        shape
                            .stroke(Color.white.opacity(0.10), lineWidth: 0.6)
                            .overlay(
                                shape
                                    .stroke(Color.white.opacity(0.20), lineWidth: 1.0)
                                    .blendMode(.screen)
                            )
                    }
                }
            }
        )
        .clipShape(shape)
    }

    // Common convenience wrappers
    func glassCapsule(level: GlassTintLevel) -> some View {
        glassBackground(level: level, in: Capsule())
    }

    func glassCircle(level: GlassTintLevel) -> some View {
        glassBackground(level: level, in: Circle())
    }
}

// MARK: - Soft Press ButtonStyle (scale + dim content)

/// Environment key that broadcasts whether a soft-press button is currently pressed.
/// Content views read this to dim themselves while backgrounds stay fully opaque.
private struct SoftPressedKey: EnvironmentKey {
    static let defaultValue: Bool = false
}

extension EnvironmentValues {
    var isSoftPressed: Bool {
        get { self[SoftPressedKey.self] }
        set { self[SoftPressedKey.self] = newValue }
    }
}

/// Applies 50% opacity when inside a pressed `.softPress` button.
/// Attach to content layers that should dim on press (not backgrounds).
///
///     SomePillContent(...)
///         .softPressFade()
///         .background { GlassContainer(...) }  // stays fully opaque
///
public struct SoftPressFadeModifier: ViewModifier {
    @Environment(\.isSoftPressed) private var isPressed

    public func body(content: Content) -> some View {
        content.opacity(isPressed ? 0.5 : 1.0)
    }
}

public extension View {
    func softPressFade() -> some View {
        modifier(SoftPressFadeModifier())
    }
}

/// A reusable press-effect style: scales to 90% with a subtle spring on press.
/// Content dims to 50% only if it applies `.softPressFade()` — backgrounds stay opaque.
///
///     Button { ... } label: {
///         Text("Label").softPressFade()
///             .background { ... }  // unaffected
///     }
///     .buttonStyle(.softPress)
///
public struct SoftPressButtonStyle: ButtonStyle {
    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .environment(\.isSoftPressed, configuration.isPressed)
            .scaleEffect(configuration.isPressed ? 0.9 : 1.0)
            .animation(.spring(response: 0.35, dampingFraction: 0.7), value: configuration.isPressed)
    }
}

extension ButtonStyle where Self == SoftPressButtonStyle {
    /// A press-effect style that scales to 90% and dims `.softPressFade()` content to 50%.
    static var softPress: SoftPressButtonStyle { SoftPressButtonStyle() }
}

// MARK: - ButtonStyle that mirrors system .glass (with tint) and falls back on older iOS

public struct GlassButtonStyle: ButtonStyle {
    public let level: GlassTintLevel

    public init(level: GlassTintLevel = .clear) {
        self.level = level
    }

    public func makeBody(configuration: Configuration) -> some View {
        Group {
            if #available(iOS 26.0, *) {
                // Use system .glass button style; apply tint if not clear.
                if let tint = resolvedTintForSystem(level) {
                    configuration.label
                        .buttonStyle(.glass(.regular.tint(tint)))
                } else {
                    configuration.label
                        .buttonStyle(.glass)
                }
            } else {
                // Fallback: wrap label with a capsule-shaped approximation.
                configuration.label
                    .padding(.horizontal, 12)
                    .frame(height: 40, alignment: .center)
                    .background(
                        ZStack {
                            Capsule().fill(.ultraThinMaterial)
                            if let tint = resolvedFallbackTintOpacity(level) {
                                Capsule().fill(tint)
                            }
                            Capsule()
                                .stroke(Color.white.opacity(0.10), lineWidth: 0.6)
                                .overlay(
                                    Capsule()
                                        .stroke(Color.white.opacity(0.20), lineWidth: 1.0)
                                        .blendMode(.screen)
                                )
                        }
                    )
                    .clipShape(Capsule())
                    .opacity(configuration.isPressed ? 0.92 : 1.0)
                    .animation(.easeInOut(duration: 0.12), value: configuration.isPressed)
            }
        }
    }
}

// MARK: - Core container (kept for compatibility) with preset support

// A single place to render the project’s glass look with an iOS 26 path and a pre‑iOS 26 fallback.
// - shape: any InsettableShape (Circle, Capsule, RoundedRectangle)
// - tint: optional tint; on iOS 26+ we pass it to Liquid Glass; on fallback we underlay with a tinted fill.
public struct GlassContainer<S: InsettableShape, Content: View>: View {
    let shape: S
    let tint: Color?
    @ViewBuilder let content: () -> Content

    // Existing API (kept): explicit tint color
    public init(in shape: S, tint: Color? = nil, @ViewBuilder content: @escaping () -> Content) {
        self.shape = shape
        self.tint = tint
        self.content = content
    }

    // New convenience: preset level
    public init(in shape: S, level: GlassTintLevel, @ViewBuilder content: @escaping () -> Content) {
        self.shape = shape
        self.tint = resolvedTintForSystem(level) // may be nil on iOS 26+
        self.content = content
    }

    public var body: some View {
        Group {
            if #available(iOS 26.0, *) {
                GlassEffectContainer {
                    content()
                        .background(Color.clear)
                }
                .glassEffect(tint, in: shape)
            } else {
                ZStack {
                    shape.fill(.ultraThinMaterial)
                    if let tint {
                        // For fallback, the tint color should include its intended opacity already.
                        shape.fill(tint)
                    }
                    shape
                        .stroke(Color.white.opacity(0.10), lineWidth: 0.6)
                        .overlay(
                            shape
                                .stroke(Color.white.opacity(0.20), lineWidth: 1.0)
                                .blendMode(.screen)
                        )
                    content()
                }
                .compositingGroup()
                .clipShape(shape)
            }
        }
    }
}

// Convenience: apply a glass background to any view (legacy API).
public extension View {
    func glassBackground<S: InsettableShape>(in shape: S, tint: Color? = nil) -> some View {
        background(GlassContainer(in: shape, tint: tint) { Color.clear })
            .clipShape(shape)
    }

    // Common 44x44 circle frame used by toolbar buttons.
    func glassButtonFrame(size: CGFloat = 44) -> some View {
        frame(width: size, height: size, alignment: .center)
    }
}

// Common circle button wrapper: places the label centered inside a glass circle and sizes to 44x44 by default.
// Updated to support presets via the existing GlassContainer initializer.
//
// Toggle on/off states (Jared, 2026-12-19, modelled on the
// Instagram camera's active-effect button): with `isOn` the
// button renders as white frosted glass - the caller pairs it
// with a black label - and carries a small close badge at its
// bottom-right corner: a black circle with a white x, riding
// on the button's rim. The badge is part of the button's tap
// target; tapping anywhere on the button toggles it off.
public struct GlassCircleButton<Label: View>: View {
    let size: CGFloat
    let isOn: Bool
    let action: () -> Void
    @ViewBuilder let label: () -> Label

    public init(size: CGFloat = 44, isOn: Bool = false, action: @escaping () -> Void, @ViewBuilder label: @escaping () -> Label) {
        self.size = size
        self.isOn = isOn
        self.action = action
        self.label = label
    }

    public var body: some View {
        Button(action: action) {
            ZStack {
                if isOn {
                    GlassContainer(in: Circle(), tint: Color.white.opacity(0.72)) {
                        ZStack { label() }
                            .frame(width: size, height: size, alignment: .center)
                    }
                } else {
                    GlassContainer(in: Circle(), level: .clear) {
                        ZStack { label() }
                            .frame(width: size, height: size, alignment: .center)
                    }
                }
                if isOn {
                    // Close badge: black circle, white x,
                    // centred on the rim at the bottom-right.
                    Circle()
                        .fill(Color.black)
                        .frame(width: 18, height: 18)
                        .overlay(
                            Image(systemName: "xmark")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(.white)
                        )
                        .offset(x: size * 0.30, y: size * 0.30)
                        .transition(.scale.combined(with: .opacity))
                }
            }
            .frame(width: size, height: size, alignment: .center)
        }
        .buttonStyle(.plain)
        .contentShape(Rectangle())
        .glassButtonFrame(size: size)
    }
}

// Common capsule label wrapper: draws a capsule glass background around its content.
// Default preset is .clear; customize by changing the `level` here if desired.
public struct GlassCapsuleLabel<Content: View>: View {
    let height: CGFloat
    let tint: Color?
    @ViewBuilder let content: () -> Content

    public init(height: CGFloat = 44, tint: Color? = nil, @ViewBuilder content: @escaping () -> Content) {
        self.height = height
        self.tint = tint
        self.content = content
    }

    public var body: some View {
        // If a custom tint is provided, honor it; otherwise use clear preset.
        if let tint {
            GlassContainer(in: Capsule(), tint: tint) {
                content()
                    .frame(height: height, alignment: .center)
            }
        } else {
            GlassContainer(in: Capsule(), level: .clear) {
                content()
                    .frame(height: height, alignment: .center)
            }
        }
    }
}
