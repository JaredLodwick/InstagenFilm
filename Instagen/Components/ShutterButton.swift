//
//  ShutterButton.swift
//  Instagen
//
//  Created by Assistant on 2026-01-20.
//

import SwiftUI

// MARK: - Video Capture Feature Flag

/// Set to `true` to enable video recording capability, `false` for photo-only mode.
let isVideoCaptureEnabled: Bool = false

// MARK: - Circular Rim Stroke View

/// 1px reflective gradient stroke around a circular shape, driven by gyroscope angle.
struct CircularRimStrokeView: View {
    var diameter: CGFloat
    var angleDegrees: Double
    var strokeOpacity: Double = 0.5

    @Environment(\.displayScale) private var displayScale: CGFloat

    private var lineWidth: CGFloat {
        max(1.0 / max(displayScale, 1.0), 0.75)
    }

    private var gradient: LinearGradient {
        // Single peak at center creates 2 white points on the circle (top and bottom).
        // With the -22° base rotation from gyro (matching native liquid glass angle),
        // highlights appear at ~11 o'clock and ~5 o'clock positions.
        let stops: [Gradient.Stop] = [
            .init(color: .white.opacity(0.0), location: 0.00),
            .init(color: .white.opacity(1.0), location: 0.50),
            .init(color: .white.opacity(0.0), location: 1.00),
        ]
        return LinearGradient(gradient: Gradient(stops: stops),
                              startPoint: .leading,
                              endPoint: .trailing)
    }

    var body: some View {
        ZStack {
            gradient
                .rotationEffect(.degrees(angleDegrees))
                .frame(width: diameter + lineWidth * 2, height: diameter + lineWidth * 2)
                .mask(
                    Circle()
                        .stroke(style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round))
                        .frame(width: diameter, height: diameter)
                )
                .opacity(strokeOpacity)
        }
        .frame(width: diameter + lineWidth * 2, height: diameter + lineWidth * 2)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

// MARK: - Shutter Button View

struct ShutterButton: View {
    // State bindings
    let isRecordingVideo: Bool
    let videoRecordingStartTime: Date?
    let maxVideoRecordingDuration: TimeInterval
    let isCaptureCooldownActive: Bool
    let angleDegrees: Double  // Gyro angle from parent

    // Sizing
    var outerSize: CGFloat = 74
    var innerSize: CGFloat = 66
    var innerCornerRadius: CGFloat = 35
    
    // Computed sizing
    private var rimDiameter: CGFloat { outerSize + 6 } // 1px stroke sits 3px outside

    // Liquid metal effect parameters (static — created once)
    private static let liquidMetalParameters = PresetStyle.medium.makeParameters()
    
    var body: some View {
        ZStack {
            // Layer 1: Main button background — dark metallic gradient (rotates with gyroscope)
            // Gradient flips when cooldown is active (dark top → light bottom becomes light top → dark bottom)
            Circle()
                .fill(LinearGradient(
                    colors: isCaptureCooldownActive
                        ? [Color(white: 0.04), Color(white: 0.14)]
                        : [Color(white: 0.14), Color(white: 0.04)],
                    startPoint: .top, endPoint: .bottom
                ))
                .frame(width: outerSize, height: outerSize)
                .rotationEffect(.degrees(angleDegrees))
                .overlay {
                    NoiseOverlay()
                        .clipShape(Circle())
                        .frame(width: outerSize, height: outerSize)
                }
                .overlay {
                    MetallicBackgroundView(parameters: Self.liquidMetalParameters)
                        .frame(width: outerSize, height: outerSize)
                        .clipShape(Circle())
                        .blendMode(.plusLighter)
                }
                .animation(.easeInOut(duration: 0.2), value: isCaptureCooldownActive)

            // Layer 2: Animated liquid metal stroke (dims to half brightness during cooldown)
            LiquidMetalStroke(
                diameter: outerSize + 4,
                parameters: Self.liquidMetalParameters,
                highlightScale: isCaptureCooldownActive ? 0.5 : 1.0
            )

            // Layer 3: Video recording progress — red intelligence glow (on top)
            if isRecordingVideo {
                Circle()
                    .intelligenceStroke(
                        strokeWidth: 1.5, blurRadius: 0.0, isInside: false,
                        segmentLength: 0.7, extraBlur: -6.7,
                        taperWidth: 0.34, glowIntensity: 1.0,
                        waveAmplitude: 0.0, waveSpeed: 0.0, waveFrequency: 0.0,
                        symmetricTaper: true, colorSpread: 0.05, coreBlur: 0.0,
                        glareIntensity: 2.7, glareSize: 0.15,
                        bloomTightness: 0.93, sparkleAmount: 0.9,
                        breathingMode: false,
                        fillStartTime: videoRecordingStartTime,
                        fillDuration: maxVideoRecordingDuration,
                        colorPalette: .red
                    )
                    .frame(width: outerSize, height: outerSize)
                    .rotationEffect(.degrees(-90))
            }
            
            // (The prompt-module icon overlay that used to sit here was
            // removed with the style system; the fork's shutter is plain.)
        }
        .frame(width: rimDiameter, height: rimDiameter)
    }
}

// MARK: - Color Extension for Hex

extension Color {
    init(hex: String) {
        let hex = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var int: UInt64 = 0
        Scanner(string: hex).scanHexInt64(&int)
        let a, r, g, b: UInt64
        switch hex.count {
        case 3: // RGB (12-bit)
            (a, r, g, b) = (255, (int >> 8) * 17, (int >> 4 & 0xF) * 17, (int & 0xF) * 17)
        case 6: // RGB (24-bit)
            (a, r, g, b) = (255, int >> 16, int >> 8 & 0xFF, int & 0xFF)
        case 8: // ARGB (32-bit)
            (a, r, g, b) = (int >> 24, int >> 16 & 0xFF, int >> 8 & 0xFF, int & 0xFF)
        default:
            (a, r, g, b) = (255, 0, 0, 0)
        }
        self.init(
            .sRGB,
            red: Double(r) / 255,
            green: Double(g) / 255,
            blue: Double(b) / 255,
            opacity: Double(a) / 255
        )
    }
}

// MARK: - Preview

#Preview("ShutterButton") {
    ZStack {
        Color.black.ignoresSafeArea()
        
        VStack(spacing: 40) {
            Text("Default State").foregroundColor(.white).font(.caption)
            ShutterButton(
                isRecordingVideo: false,
                videoRecordingStartTime: nil,
                maxVideoRecordingDuration: 10,
                isCaptureCooldownActive: false,
                angleDegrees: 45
            )

            Text("Recording State").foregroundColor(.white).font(.caption)
            ShutterButton(
                isRecordingVideo: true,
                videoRecordingStartTime: Date().addingTimeInterval(-6.5),
                maxVideoRecordingDuration: 10,
                isCaptureCooldownActive: false,
                angleDegrees: 120
            )

            Text("No Credits").foregroundColor(.white).font(.caption)
            ShutterButton(
                isRecordingVideo: false,
                videoRecordingStartTime: nil,
                maxVideoRecordingDuration: 10,
                isCaptureCooldownActive: false,
                angleDegrees: 200
            )

            Text("Cooldown").foregroundColor(.white).font(.caption)
            ShutterButton(
                isRecordingVideo: false,
                videoRecordingStartTime: nil,
                maxVideoRecordingDuration: 10,
                isCaptureCooldownActive: true,
                angleDegrees: 45
            )
        }
    }
}
