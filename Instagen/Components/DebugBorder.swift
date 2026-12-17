//
//  DebugBorder.swift
//  Instagen
//
//  Debug helper that adds 1px inside strokes to UI views when "Debug view" is enabled in Settings.
//  Uses random colors from a predefined palette for easy visual distinction.
//

import SwiftUI

// MARK: - Debug Color Palette

private let debugPalette: [Color] = [
    Color(hex: 0x0a1612),
    Color(hex: 0x8fb3a5),
    Color(hex: 0xe85d04),
    Color(hex: 0x8a5a8a),
    Color(hex: 0x3a7a8c),
    Color(hex: 0x4a8c5c)
]

private func randomDebugColor() -> Color {
    debugPalette.randomElement() ?? .red
}

// MARK: - Debug Border Modifier

/// A ViewModifier that adds a 1px inside stroke when debug mode is enabled.
/// Uses @State to ensure the color is picked once and remains stable.
struct DebugBorderModifier: ViewModifier {
    @AppStorage("settings.debugView") private var debugView: Bool = false
    
    /// Random color assigned once on first render
    @State private var borderColor: Color = randomDebugColor()
    
    func body(content: Content) -> some View {
        content
            .overlay {
                if debugView {
                    ContainerRelativeShape()
                        .stroke(borderColor, lineWidth: 1)
                        .allowsHitTesting(false)
                }
            }
    }
}

/// A variant that uses a specific shape for the border (for views without ContainerRelativeShape)
struct DebugBorderShapeModifier<S: Shape>: ViewModifier {
    @AppStorage("settings.debugView") private var debugView: Bool = false
    
    let shape: S
    
    /// Random color assigned once on first render
    @State private var borderColor: Color = randomDebugColor()
    
    func body(content: Content) -> some View {
        content
            .overlay {
                if debugView {
                    shape
                        .stroke(borderColor, lineWidth: 1)
                        .allowsHitTesting(false)
                }
            }
    }
}

// MARK: - View Extension

extension View {
    /// Adds a debug border when "Debug view" is enabled in Settings.
    /// Uses ContainerRelativeShape to match the view's shape.
    func debugBorder() -> some View {
        modifier(DebugBorderModifier())
    }
    
    /// Adds a debug border with a specific shape when "Debug view" is enabled in Settings.
    func debugBorder<S: Shape>(_ shape: S) -> some View {
        modifier(DebugBorderShapeModifier(shape: shape))
    }
}

// MARK: - Color Hex Initializer

private extension Color {
    init(hex: UInt) {
        self.init(
            red: Double((hex >> 16) & 0xFF) / 255.0,
            green: Double((hex >> 8) & 0xFF) / 255.0,
            blue: Double(hex & 0xFF) / 255.0
        )
    }
}

