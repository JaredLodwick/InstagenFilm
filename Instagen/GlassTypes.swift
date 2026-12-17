//
//  GlassTypes.swift
//  GlassShader
//
//  Created by Jared Lodwick on 12/2/25.
//

import SwiftUI

// MARK: - Glass Mode
public enum GlassMode {
    /// The glass reveals a custom background view provided in the closure.
    /// This allows for "X-ray" effects where the glass reveals a different world than what is behind it.
    case customBackground

    /// The glass is transparent and sits on top of the parent view.
    /// Note: Due to SwiftUI shader limitations, refractive distortion of the parent layer
    /// is not possible without the X-ray technique. This mode will render the glass surface (specular, rim, tint)
    /// but will not warp the content behind it unless `compositingGroup` effects are used in specific ways.
    case sampleParentLayer
}

// MARK: - Glass Configuration
public struct GlassConfig {
    // Refraction
    public var zoom: CGFloat
    public var distortion: CGFloat
    public var bevelSize: CGFloat
    public var aberration: CGFloat
    
    // Surface
    public var rimSize: CGFloat
    public var rimStrength: CGFloat
    public var specularStrength: CGFloat
    public var blurStrength: CGFloat
    public var sparkleStrength: CGFloat
    public var noiseStrength: CGFloat
    public var tintColor: Color
    public var tintIntensity: CGFloat
    
    // Physics
    public var physicsEnabled: Bool
    public var warpStrength: CGFloat
    public var throwStrength: CGFloat
    public var springStiffness: CGFloat
    public var springDamping: CGFloat
    
    // Ripples
    public var ripplesEnabled: Bool
    public var rippleSensitivity: CGFloat
    public var rippleDecay: CGFloat
    public var rippleFrequency: CGFloat
    public var rippleSpeed: CGFloat

    // HDR
    public var hdrBoost: CGFloat
    
    // MARK: - Presets
    public static let clear = GlassConfig(
        zoom: 0.20,
        distortion: 44.5,
        bevelSize: 13.0,
        aberration: 0.1,
        rimSize: 7.4,
        rimStrength: 0.5,
        specularStrength: 0.44,
        blurStrength: 0.0,
        sparkleStrength: 0.0,
        noiseStrength: 0.0,
        tintColor: .black,
        tintIntensity: 0.0,
        physicsEnabled: true,
        warpStrength: 0.25,
        throwStrength: 0.02,
        springStiffness: 30.0,
        springDamping: 4,
        ripplesEnabled: true,
        rippleSensitivity: 0.05,
        rippleDecay: 4.3,
        rippleFrequency: 0.02,
        rippleSpeed: 3.6,
        hdrBoost: 1.5
    )

    public static let frosted = GlassConfig(
        zoom: 0.20,
        distortion: 44.5,
        bevelSize: 13.0,
        aberration: 0.1,
        rimSize: 7.4,
        rimStrength: 0.5,
        specularStrength: 0.40,
        blurStrength: 1.6,
        sparkleStrength: 0.0,
        noiseStrength: 2.0,
        tintColor: .black,
        tintIntensity: 0.0,
        physicsEnabled: true,
        warpStrength: 0.25,
        throwStrength: 0.02,
        springStiffness: 30.0,
        springDamping: 4,
        ripplesEnabled: true,
        rippleSensitivity: 0.05,
        rippleDecay: 4.3,
        rippleFrequency: 0.02,
        rippleSpeed: 3.6,
        hdrBoost: 1.5
    )

    public init(
        zoom: CGFloat = 0.05,
        distortion: CGFloat = 15.0,
        bevelSize: CGFloat = 60.0,
        aberration: CGFloat = 0.03,
        rimSize: CGFloat = 2.0,
        rimStrength: CGFloat = 0.5,
        specularStrength: CGFloat = 0.8,
        blurStrength: CGFloat = 0.0,
        sparkleStrength: CGFloat = 0.0,
        noiseStrength: CGFloat = 0.2,
        tintColor: Color = .cyan,
        tintIntensity: CGFloat = 0.0,
        physicsEnabled: Bool = true,
        warpStrength: CGFloat = 0.5,
        throwStrength: CGFloat = 0.2,
        springStiffness: CGFloat = 80.0,
        springDamping: CGFloat = 8.0,
        ripplesEnabled: Bool = true,
        rippleSensitivity: CGFloat = 1.0,
        rippleDecay: CGFloat = 1.0,
        rippleFrequency: CGFloat = 0.05,
        rippleSpeed: CGFloat = 2.0,
        hdrBoost: CGFloat = 1.5
    ) {
        self.zoom = zoom
        self.distortion = distortion
        self.bevelSize = bevelSize
        self.aberration = aberration
        self.rimSize = rimSize
        self.rimStrength = rimStrength
        self.specularStrength = specularStrength
        self.blurStrength = blurStrength
        self.sparkleStrength = sparkleStrength
        self.noiseStrength = noiseStrength
        self.tintColor = tintColor
        self.tintIntensity = tintIntensity
        self.physicsEnabled = physicsEnabled
        self.warpStrength = warpStrength
        self.throwStrength = throwStrength
        self.springStiffness = springStiffness
        self.springDamping = springDamping
        self.ripplesEnabled = ripplesEnabled
        self.rippleSensitivity = rippleSensitivity
        self.rippleDecay = rippleDecay
        self.rippleFrequency = rippleFrequency
        self.rippleSpeed = rippleSpeed
        self.hdrBoost = hdrBoost
    }
}

// MARK: - Auth Glass Config
public struct AuthGlassConfig {
    public static let menu = GlassConfig(
        zoom: 0.22,
        distortion: 40.0,
        bevelSize: 72.0,
        aberration: 0.08,
        rimSize: 8.0,
        rimStrength: 0.4,
        specularStrength: 0.20,
        blurStrength: 0.0,
        sparkleStrength: 0.0,
        noiseStrength: 0.0,
        tintColor: .white,
        tintIntensity: 0.00,
        physicsEnabled: true,
        warpStrength: 0.35,
        throwStrength: 0.03,
        springStiffness: 35.0,
        springDamping: 6.0,
        ripplesEnabled: true,
        rippleSensitivity: 0.08,
        rippleDecay: 3.5,
        rippleFrequency: 0.02,
        rippleSpeed: 3.0,
        hdrBoost: 1.5
    )

    public static let menuSquished = GlassConfig(
        zoom: 0.02,
        distortion: 10.0,
        bevelSize: 12.0,
        aberration: 0.15,
        rimSize: 12.0,
        rimStrength: 0.6,
        specularStrength: 0.22,
        blurStrength: 0.0,
        sparkleStrength: 0.0,
        noiseStrength: 0.0,
        tintColor: .white,
        tintIntensity: 0.00,
        physicsEnabled: true,
        warpStrength: 0.50,
        throwStrength: 0.03,
        springStiffness: 35.0,
        springDamping: 6.0,
        ripplesEnabled: true,
        rippleSensitivity: 0.12,
        rippleDecay: 3.5,
        rippleFrequency: 0.02,
        rippleSpeed: 3.0,
        hdrBoost: 1.5
    )
}

// MARK: - Camera Footer Pill Config
public struct CameraFooterPillConfig {
    // Historical preset from the original Instagen app, kept for
    // reference. The film stock carousel's pill does NOT use it:
    // like the original StyleCarousel, the pill is a system
    // GlassContainer capsule over the scrolling under-labels.
    // (An "enhanced" filmCarousel refractive-shader preset lived
    // here briefly on Dec 16, 2026; Jared rejected its look on
    // device and it was removed with the shader pill it fed.)
    public static let stylePickerPill = GlassConfig(
        zoom: 0.18,             // Increased from 0.05 for more zoom refraction
        distortion: 25.0,       // Increased from 0.15 for visible edge warping
        bevelSize: 0.20,         // Increased from 0.20 for better edge definition
        aberration: 0.08,       // Increased for subtle chromatic effect
        rimSize: 2.0,
        rimStrength: 0.4,
        specularStrength: 0.15,
        blurStrength: 0.0,      // Keep at 0 for clear glass
        sparkleStrength: 0.0,
        noiseStrength: 0.0,
        tintColor: .white,
        tintIntensity: 0.00,
        physicsEnabled: false,
        warpStrength: 0.0,
        throwStrength: 0.0,
        springStiffness: 0.0,
        springDamping: 0.0,
        ripplesEnabled: false,
        rippleSensitivity: 0.0,
        rippleDecay: 0.0,
        rippleFrequency: 0.0,
        rippleSpeed: 0.0,
        hdrBoost: 1.5
    )
}
