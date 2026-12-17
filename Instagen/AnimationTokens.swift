// AnimationTokens.swift
import SwiftUI

enum AnimationTokens {
    // Shared spring for camera chrome/menu choreography
    static let cameraChromeSpring: Animation = .spring(
        response: 0.42,        // overall timescale (seconds)
        dampingFraction: 0.82, // 1.0 = critically damped; <1 adds bounce
        blendDuration: 0.20    // smooth transitions between animations
    )
}
