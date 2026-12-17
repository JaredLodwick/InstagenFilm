import SwiftUI

@Observable
class EffectParameters {
    var animationSpeed: Double = 0.18
    var strokeWidth: Double = 2.0
    var warmCoolBalance: Double = 0.0
    var highlightIntensity: Double = 1.0
    var chromaticAberration: Double = 0.4
    var noiseDistortion: Double = 0.1
    var gradientAngle: Double = 0.0
    var noiseAngle: Double = 163.0     // degrees, direction the noise drifts
    var noiseDensity: Double = 2.0     // noise feature scale (lower = larger/broader)
    var noiseContrast: Double = 2.0    // pow exponent — sharpness of highlights
    var noiseOctaves: Double = 3.0     // fBM layers (1 = smooth, 4+ = detailed)
    var noiseLacunarity: Double = 2.0  // frequency multiplier per octave
    var noisePersistence: Double = 0.5 // amplitude decay per octave
    var hdrBoost: Double = 1.5         // EDR peak multiplier (0 = SDR only, 2+ = bright)

    // Background controls
    var bgNoiseScale: Double = 1.5
    var bgHighlightIntensity: Double = 0.012
    var bgHighlightWidth: Double = 0.35
    var bgNoiseSpeed: Double = 0.02
    var bgHdrBoost: Double = 1.5
}

enum PresetStyle: String, CaseIterable, Identifiable {
    case ultraLight
    case light
    case medium

    var id: String { rawValue }

    var label: String {
        switch self {
        case .ultraLight: "Ultra Light"
        case .light: "Light"
        case .medium: "Medium"
        }
    }

    func makeParameters() -> EffectParameters {
        let p = EffectParameters()
        switch self {
        case .ultraLight:
            p.animationSpeed = 0.05
            p.strokeWidth = 1.0
            p.warmCoolBalance = 0.5
            p.highlightIntensity = 0.5
            p.chromaticAberration = 0.2
            p.noiseDensity = 1.13
            p.noiseContrast = 3.2
            p.noiseOctaves = 2.28
            p.noiseLacunarity = 3.13
            p.noisePersistence = 0.32
        case .light:
            p.animationSpeed = 0.05
            p.strokeWidth = 1.0
            p.warmCoolBalance = 0.5
            p.highlightIntensity = 1.0
            p.chromaticAberration = 0.2
            p.noiseDensity = 1.13
            p.noiseContrast = 3.2
            p.noiseOctaves = 2.28
            p.noiseLacunarity = 3.13
            p.noisePersistence = 0.32
        case .medium:
            p.animationSpeed = 0.30
            p.warmCoolBalance = 0.5
            p.highlightIntensity = 1.4
            p.hdrBoost = 2.5
        }
        return p
    }
}
