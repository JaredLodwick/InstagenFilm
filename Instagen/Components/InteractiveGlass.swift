//
//  InteractiveGlass.swift
//  GlassShader
//
//  Created by Jared Lodwick on 12/2/25.
//

import SwiftUI

// Preference key to track global frame for quadrant detection
struct GlobalFrameKey: PreferenceKey {
    static var defaultValue: CGRect = .zero
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
        value = nextValue()
    }
}

struct InteractiveGlass<Background: View>: View {
    // Configuration
    var config: GlassConfig
    var size: CGSize
    var cornerRadius: CGFloat
    
    // Lighting
    var lightAngle: CGFloat
    var lightIntensity: CGFloat
    
    // Operation Mode
    var mode: GlassMode
    
    // Background Content (What gets refracted in customBackground mode)
    var backgroundView: Background
    
    // Internal Physics State
    @State private var positionOffset: CGSize = .zero
    @State private var isDragging: Bool = false
    @State private var dragAnchor: CGSize = .zero
    @State private var dragVelocity: CGSize = .zero
    @State private var lastDragValue: DragGesture.Value?
    @State private var lastDragTime: TimeInterval = 0
    @State private var rippleOffset: CGSize = .zero
    
    // Snap / Handle Logic
    @State private var globalFrame: CGRect = .zero
    @State private var dragStartTime: TimeInterval = 0
    @State private var snapTarget: CGSize = .zero
    
    // Simulation State
    @State private var simStartTime: TimeInterval = 0
    @State private var simStartOffset: CGSize = .zero
    @State private var simStartVelocity: CGSize = .zero
    @State private var simInitialInertia: CGSize = .zero
    @State private var simReleaseRippleEnergy: CGFloat = 0.0
    
    // Time Reference
    @State private var startTime = Date()
    @State private var outOfBoundsStartTime: TimeInterval?
    
    // Performance: "At rest" detection to pause expensive animation updates
    @State private var isAtRest: Bool = true
    @State private var restFrameCount: Int = 0
    private let restThreshold: CGFloat = 0.1 // Velocity threshold for "at rest"
    private let restFramesRequired: Int = 30 // ~0.5 seconds at 60fps

    // Optional drag bounds — when set, applies rubber-band resistance past the boundary
    var dragBounds: CGRect? = nil


    // Designated Initializer
    init(
        config: GlassConfig,
        size: CGSize,
        cornerRadius: CGFloat,
        lightAngle: CGFloat = 225,
        lightIntensity: CGFloat = 1.0,
        mode: GlassMode = .customBackground,
        dragBounds: CGRect? = nil,
        @ViewBuilder background: () -> Background
    ) {
        self.config = config
        self.size = size
        self.cornerRadius = cornerRadius
        self.lightAngle = lightAngle
        self.lightIntensity = lightIntensity
        self.mode = mode
        self.dragBounds = dragBounds
        self.backgroundView = background()
    }
    
    var body: some View {
        // Note: TimelineView(.animation) runs continuously, but we optimize by:
        // 1. Passing static time (0) to shader when at rest (eliminates time-based calculations)
        // 2. Skipping rest state updates when velocity is low
        TimelineView(.animation) { timeline in
            let time = timeline.date.timeIntervalSince(startTime)
            
            // 1. Calculate Physics
            let physics = calculatePhysics(at: time)
            let currentPos = physics.position
            let inertia = physics.inertia
            
            // 2. Calculate Ripples
            let rippleState = calculateRippleDynamics(at: time)
            
            // 3. Update "at rest" detection (only when not dragging)
            // Defer state mutations to avoid "Modifying state during view update" warnings.
            // The rest-state logic is the same — just scheduled after the body returns.
            let positionMagnitude = sqrt(currentPos.width * currentPos.width + currentPos.height * currentPos.height)
            let inertiaMagnitude = sqrt(inertia.width * inertia.width + inertia.height * inertia.height)
            let velocityMag = inertiaMagnitude
            let _ = {
                let shouldBeAtRest = !isDragging
                    && positionMagnitude < restThreshold
                    && inertiaMagnitude < restThreshold
                    && velocityMag < restThreshold
                let framesAtRest = shouldBeAtRest ? restFrameCount + 1 : 0

                if framesAtRest >= restFramesRequired && !isAtRest {
                    DispatchQueue.main.async { isAtRest = true; restFrameCount = framesAtRest }
                } else if !shouldBeAtRest && isAtRest {
                    DispatchQueue.main.async { isAtRest = false; restFrameCount = 0 }
                } else if framesAtRest != restFrameCount {
                    DispatchQueue.main.async { restFrameCount = framesAtRest }
                }
            }()
            
            // 4. Render
            ZStack {
                if mode == .customBackground {
                    // The background needs to be counter-offset so it appears stationary
                    backgroundView
                        .offset(x: -currentPos.width, y: -currentPos.height)
                } else {
                    // In sampleParentLayer mode, we don't render a background inside.
                    // We render a clear placeholder to ensure the shader has a layer to operate on (for specular/rim).
                    Color.clear
                }
            }
            // Capture global frame of the content center (before shader padding/offset)
            .background(
                GeometryReader { proxy in
                    Color.clear
                        .preference(key: GlobalFrameKey.self, value: proxy.frame(in: .global))
                }
            )
            .refractiveGlass(
                width: size.width,
                height: size.height,
                cornerRadius: cornerRadius,
                zoom: config.zoom,
                distortion: config.distortion,
                bevelSize: config.bevelSize,
                aberration: config.aberration,
                rimSize: config.rimSize,
                rimStrength: config.rimStrength,
                specularStrength: config.specularStrength,
                lightAngle: lightAngle,
                lightIntensity: lightIntensity,
                blurStrength: config.blurStrength,
                sparkleStrength: config.sparkleStrength,
                noiseStrength: config.noiseStrength,
                tintColor: config.tintColor,
                tintIntensity: config.tintIntensity,
                inertia: inertia,
                warpStrength: config.warpStrength,
                time: isAtRest ? 0 : time, // Use static time when at rest
                rippleStrength: rippleState.strength,
                rippleFrequency: rippleState.frequency,
                rippleSpeed: config.rippleSpeed,
                rippleOrigin: rippleOffset,
                enablePhysics: config.physicsEnabled,
                enableRipples: config.ripplesEnabled,
                hdrBoost: config.hdrBoost
            )
            // Light caustic: glass focuses light below rather than casting a dark shadow
            .shadow(color: .white.opacity(0.25), radius: 50, x: 0, y: 0)
            .offset(currentPos)
            .onPreferenceChange(GlobalFrameKey.self) { newFrame in
                self.globalFrame = newFrame
            }
            .gesture(
                DragGesture(coordinateSpace: .global)
                    .onChanged { value in 
                        // Wake up from rest when interaction starts
                        if isAtRest {
                            isAtRest = false
                            restFrameCount = 0
                        }
                        handleDragChanged(value, time: time) 
                    }
                    .onEnded { value in handleDragEnded(value, time: time) }
            )
            .onChange(of: time) {
                // Pass the parent view size context if possible, otherwise assume fairly standard bounds
                let safeBounds = CGSize(width: size.width * 3, height: size.height * 3)
                checkBounds(currentPos: currentPos, bounds: safeBounds, time: time)
            }
        }
    }
    
    // MARK: - Logic Helpers
    
    struct PhysicsResult {
        var position: CGSize
        var inertia: CGSize
    }
    
    func calculatePhysics(at time: TimeInterval) -> PhysicsResult {
        if isDragging {
            let rawInertiaWidth = config.physicsEnabled ? -dragVelocity.width * 0.1 : 0
            let rawInertiaHeight = config.physicsEnabled ? -dragVelocity.height * 0.1 : 0
            let maxInertia: CGFloat = 150.0
            
            let inertia = CGSize(
                width: min(max(rawInertiaWidth, -maxInertia), maxInertia),
                height: min(max(rawInertiaHeight, -maxInertia), maxInertia)
            )
            
            // Handle Snapping: Interpolate snapOffset towards snapTarget
            // Use an exponential ease-out for a "gentle glide"
            let t = time - dragStartTime
            // Decay constant of 10.0 settles in ~0.3-0.4s
            let progress = 1.0 - exp(-10.0 * t)
            
            let currentSnap = CGSize(
                width: snapTarget.width * progress,
                height: snapTarget.height * progress
            )
            
            let pos = CGSize(
                width: positionOffset.width + currentSnap.width,
                height: positionOffset.height + currentSnap.height
            )
            
            return PhysicsResult(position: pos, inertia: inertia)
        } else {
            let t = time - simStartTime
            
            // Replaced friction drift with Spring Physics (returning to 0,0)
            
            let k = max(config.springStiffness, 1.0)
            let c = max(config.springDamping, 0.0)
            let wn = sqrt(k)       // natural frequency
            let zeta = c / (2 * wn) // damping ratio
            
            let currentX: CGFloat
            let currentY: CGFloat
            
            if zeta < 1.0 {
                // Underdamped
                let wd = wn * sqrt(1.0 - zeta * zeta)
                let decay = exp(-zeta * wn * t)
                
                let x0 = simStartOffset.width
                let v0 = simStartVelocity.width
                let c1_x = x0
                let c2_x = (v0 + zeta * wn * x0) / wd
                currentX = decay * (c1_x * cos(wd * t) + c2_x * sin(wd * t))
                
                let y0 = simStartOffset.height
                let v0_y = simStartVelocity.height
                let c1_y = y0
                let c2_y = (v0_y + zeta * wn * y0) / wd
                currentY = decay * (c1_y * cos(wd * t) + c2_y * sin(wd * t))
            } else {
                // Critically Damped / Overdamped fallback
                let decay = exp(-wn * t)
                
                let x0 = simStartOffset.width
                let v0 = simStartVelocity.width
                currentX = decay * (x0 + (v0 + wn * x0) * t)
                
                let y0 = simStartOffset.height
                let v0_y = simStartVelocity.height
                currentY = decay * (y0 + (v0_y + wn * y0) * t)
            }
            
            let inertiaX, inertiaY: CGFloat
            if config.physicsEnabled {
                let w = sqrt(config.springStiffness)
                let d = config.springDamping * 0.5
                let springDecay = exp(-d * t)
                let oscillation = cos(w * t)
                inertiaX = simInitialInertia.width * springDecay * oscillation
                inertiaY = simInitialInertia.height * springDecay * oscillation
            } else {
                inertiaX = 0; inertiaY = 0
            }
            
            return PhysicsResult(position: CGSize(width: currentX, height: currentY), inertia: CGSize(width: inertiaX, height: inertiaY))
        }
    }
    
    func calculateRippleDynamics(at time: TimeInterval) -> (strength: CGFloat, frequency: CGFloat) {
        if !config.ripplesEnabled { return (0, config.rippleFrequency) }
        
        if isDragging {
            let velMag = sqrt(pow(dragVelocity.width, 2) + pow(dragVelocity.height, 2))
            let strength = velMag * 0.005 * config.rippleSensitivity
            return (strength, config.rippleFrequency)
        } else {
            let t = time - simStartTime
            let ampDecay = exp(-config.rippleDecay * 0.5 * t)
            let strength = simReleaseRippleEnergy * ampDecay
            let spreadFactor = 1.0 + (t * config.rippleDecay * 2.0)
            let frequency = config.rippleFrequency / spreadFactor
            return (strength, frequency)
        }
    }
    
    func checkBounds(currentPos: CGSize, bounds: CGSize, time: TimeInterval) {
        let xLimit = bounds.width / 2.0
        let yLimit = bounds.height / 2.0
        let isOutOfBounds = abs(currentPos.width) > xLimit || abs(currentPos.height) > yLimit
        
        if isOutOfBounds {
            if let startTime = outOfBoundsStartTime {
                if time - startTime > 1.0 {
                    withAnimation(.spring) {
                        simStartTime = time
                        simStartOffset = .zero
                        simStartVelocity = .zero
                        simInitialInertia = .zero
                        simReleaseRippleEnergy = 0.0
                        positionOffset = .zero
                        dragVelocity = .zero
                        snapTarget = .zero // Reset snap on force return
                    }
                    outOfBoundsStartTime = nil
                }
            } else {
                outOfBoundsStartTime = time
            }
        } else {
            outOfBoundsStartTime = nil
        }
    }
    
    func handleDragChanged(_ value: DragGesture.Value, time: TimeInterval) {
        if !isDragging {
            // Calculate physics state BEFORE setting isDragging to true,
            // so we capture the current spring/simulated position instead of the stale drag offset.
            let phys = calculatePhysics(at: time)
            dragAnchor = phys.position
            
            isDragging = true
            dragStartTime = time
            lastDragTime = time
            lastDragValue = value
            
            // --- Handle Snapping Logic ---
            
            // Only proceed if we have a valid global frame.
            // If frame is zero (e.g. not yet measured), skip snapping to avoid "flying away" bug.
            if globalFrame.width > 0 && globalFrame.height > 0 {
                // 1. Determine local touch position relative to the current visual center
                let center = CGPoint(x: globalFrame.midX, y: globalFrame.midY)
                let touch = value.startLocation
                let dx = touch.x - center.x
                let dy = touch.y - center.y
                
                // 2. Define the radius of the EXPANDED glass (350x350 -> Radius 175)
                // This ensures we snap to where the handle will be after expansion.
                let radius: CGFloat = 175.0
                
                // 3. Determine Quadrant and Handle Offset (relative to center)
                var handleOffset: CGSize = .zero
                
                if abs(dy) >= abs(dx) {
                    // Vertical Quadrants
                    if dy < 0 {
                        // Top Quadrant -> Snap to Top Handle (0, -R)
                        handleOffset = CGSize(width: 0, height: -radius)
                    } else {
                        // Bottom Quadrant -> Snap to Bottom Handle (0, R)
                        handleOffset = CGSize(width: 0, height: radius)
                    }
                } else {
                    // Horizontal Quadrants
                    if dx < 0 {
                        // Left Quadrant -> Snap to Left Handle (-R, 0)
                        handleOffset = CGSize(width: -radius, height: 0)
                    } else {
                        // Right Quadrant -> Snap to Right Handle (R, 0)
                        handleOffset = CGSize(width: radius, height: 0)
                    }
                }
                
                // 4. Calculate the snap required to bring the Handle to the Touch Point
                // Target Position: Center + handleOffset = Touch
                // Shift Required (Snap) = Touch - handleOffset - (Center relative to anchor)
                // Since `dragAnchor` + `translation`(0) is the base, `snapTarget` is the extra offset.
                // Simplified: The offset vector from handle to touch is (dx, dy) - handleOffset.
                snapTarget = CGSize(width: dx - handleOffset.width, height: dy - handleOffset.height)
            } else {
                snapTarget = .zero
            }
        }
        
        let centerX = globalFrame.midX
        let centerY = globalFrame.midY
        rippleOffset = CGSize(width: value.location.x - centerX, height: value.location.y - centerY)
        
        let dt = time - lastDragTime
        if dt > 0.001 {
            let deltaX = value.translation.width - (lastDragValue?.translation.width ?? 0)
            let deltaY = value.translation.height - (lastDragValue?.translation.height ?? 0)
            let newVel = CGSize(width: deltaX / dt, height: deltaY / dt)
            dragVelocity = CGSize(
                width: dragVelocity.width * 0.7 + newVel.width * 0.3,
                height: dragVelocity.height * 0.7 + newVel.height * 0.3
            )
            lastDragTime = time
            lastDragValue = value
        }
        
        let rawOffset = CGSize(
            width: dragAnchor.width + value.translation.width,
            height: dragAnchor.height + value.translation.height
        )
        positionOffset = applyRubberBand(rawOffset)
    }

    /// Applies rubber-band dampening when the offset exceeds `dragBounds`.
    /// Within bounds the offset passes through unchanged; past the edge, excess
    /// distance is compressed logarithmically so the glass feels increasingly taut.
    private func applyRubberBand(_ offset: CGSize) -> CGSize {
        guard let bounds = dragBounds else { return offset }
        return CGSize(
            width: rubberClamp(offset.width, min: bounds.minX, max: bounds.maxX),
            height: rubberClamp(offset.height, min: bounds.minY, max: bounds.maxY)
        )
    }

    private func rubberClamp(_ value: CGFloat, min lo: CGFloat, max hi: CGFloat) -> CGFloat {
        let dimension = hi - lo
        guard dimension > 0 else { return value }
        if value < lo {
            let excess = lo - value
            return lo - dimension * (1 - 1 / (excess / dimension * 0.55 + 1))
        } else if value > hi {
            let excess = value - hi
            return hi + dimension * (1 - 1 / (excess / dimension * 0.55 + 1))
        }
        return value
    }
    
    func handleDragEnded(_ value: DragGesture.Value, time: TimeInterval) {
        isDragging = false
        simStartTime = time
        
        // Finalize the snap position so the spring-back starts from the snapped location
        let t = time - dragStartTime
        let progress = 1.0 - exp(-10.0 * t)
        let finalSnap = CGSize(
            width: snapTarget.width * progress,
            height: snapTarget.height * progress
        )
        
        simStartOffset = CGSize(
            width: positionOffset.width + finalSnap.width,
            height: positionOffset.height + finalSnap.height
        )
        
        // Reset snap target for next interaction
        snapTarget = .zero
        
        simStartVelocity = CGSize(
            width: dragVelocity.width * config.throwStrength,
            height: dragVelocity.height * config.throwStrength
        )
        
        if config.physicsEnabled {
            simInitialInertia = CGSize(width: -dragVelocity.width * 0.1, height: -dragVelocity.height * 0.1)
        } else {
            simInitialInertia = .zero
        }
        
        if config.ripplesEnabled {
            let velMag = sqrt(pow(dragVelocity.width, 2) + pow(dragVelocity.height, 2))
            simReleaseRippleEnergy = velMag * 0.005 * config.rippleSensitivity
        } else {
            simReleaseRippleEnergy = 0.0
        }
        dragVelocity = .zero
    }
}

// MARK: - Convenience Init for Transparent Mode
extension InteractiveGlass where Background == EmptyView {
    init(
        config: GlassConfig,
        size: CGSize,
        cornerRadius: CGFloat,
        lightAngle: CGFloat = 225,
        lightIntensity: CGFloat = 1.0,
        mode: GlassMode = .sampleParentLayer
    ) {
        self.config = config
        self.size = size
        self.cornerRadius = cornerRadius
        self.lightAngle = lightAngle
        self.lightIntensity = lightIntensity
        self.mode = mode
        self.dragBounds = nil
        self.backgroundView = EmptyView()
    }
}

// MARK: - View Modifiers

struct RefractiveGlassModifier: ViewModifier {
    var width: CGFloat
    var height: CGFloat
    var cornerRadius: CGFloat
    var zoom: CGFloat
    var distortion: CGFloat
    var bevelSize: CGFloat
    var aberration: CGFloat
    var rimSize: CGFloat
    var rimStrength: CGFloat
    var specularStrength: CGFloat
    var lightAngle: CGFloat
    var lightIntensity: CGFloat
    var blurStrength: CGFloat
    var sparkleStrength: CGFloat
    var noiseStrength: CGFloat
    var tintColor: Color
    var tintIntensity: CGFloat
    var inertia: CGSize
    var warpStrength: CGFloat
    var time: TimeInterval
    var rippleStrength: CGFloat
    var rippleFrequency: CGFloat
    var rippleSpeed: CGFloat
    var rippleOrigin: CGSize
    var enablePhysics: Bool
    var enableRipples: Bool
    var hdrBoost: CGFloat

    func body(content: Content) -> some View {
        // Reduced padding from 200 to 150 for performance (less overdraw)
        let padding: CGFloat = 150
        content
            .frame(width: width + padding, height: height + padding)
            .visualEffect { content, proxy in
                content.layerEffect(
                    ShaderLibrary.refractiveGlass(
                        .float2(width, height),
                        .float2(proxy.size),
                        .float(cornerRadius),
                        .float(zoom),
                        .float(distortion),
                        .float(bevelSize),
                        .float(aberration),
                        .float(rimSize),
                        .float(rimStrength),
                        .float(specularStrength),
                        .float(lightAngle),
                        .float(lightIntensity),
                        .float(blurStrength),
                        .float(sparkleStrength),
                        .float(noiseStrength),
                        .color(tintColor),
                        .float(tintIntensity),
                        .float2(inertia),
                        .float(warpStrength),
                        .float(time),
                        .float(rippleStrength),
                        .float(rippleFrequency),
                        .float(rippleSpeed),
                        .float2(rippleOrigin),
                        .float(enablePhysics ? 1.0 : 0.0),
                        .float(enableRipples ? 1.0 : 0.0),
                        .float(hdrBoost)
                    ),
                    maxSampleOffset: .init(width: 75, height: 75) // Reduced from 100 to match lower padding
                )
            }
            .allowedDynamicRange(.high)
            // Strict hit testing for the actual glass shape
            // The frame is inflated by padding (150 total, 75 each side).
            // We inset the hit shape to match the visual glass size.
            .contentShape(RoundedRectangle(cornerRadius: cornerRadius).inset(by: padding / 2))
    }
}

extension View {
    func refractiveGlass(
        width: CGFloat,
        height: CGFloat,
        cornerRadius: CGFloat,
        zoom: CGFloat,
        distortion: CGFloat,
        bevelSize: CGFloat,
        aberration: CGFloat,
        rimSize: CGFloat,
        rimStrength: CGFloat,
        specularStrength: CGFloat,
        lightAngle: CGFloat,
        lightIntensity: CGFloat,
        blurStrength: CGFloat,
        sparkleStrength: CGFloat,
        noiseStrength: CGFloat,
        tintColor: Color,
        tintIntensity: CGFloat,
        inertia: CGSize,
        warpStrength: CGFloat,
        time: TimeInterval,
        rippleStrength: CGFloat,
        rippleFrequency: CGFloat,
        rippleSpeed: CGFloat,
        rippleOrigin: CGSize = .zero,
        enablePhysics: Bool = true,
        enableRipples: Bool = true,
        hdrBoost: CGFloat = 1.5
    ) -> some View {
        self.modifier(RefractiveGlassModifier(
            width: width,
            height: height,
            cornerRadius: cornerRadius,
            zoom: zoom,
            distortion: distortion,
            bevelSize: bevelSize,
            aberration: aberration,
            rimSize: rimSize,
            rimStrength: rimStrength,
            specularStrength: specularStrength,
            lightAngle: lightAngle,
            lightIntensity: lightIntensity,
            blurStrength: blurStrength,
            sparkleStrength: sparkleStrength,
            noiseStrength: noiseStrength,
            tintColor: tintColor,
            tintIntensity: tintIntensity,
            inertia: inertia,
            warpStrength: warpStrength,
            time: time,
            rippleStrength: rippleStrength,
            rippleFrequency: rippleFrequency,
            rippleSpeed: rippleSpeed,
            rippleOrigin: rippleOrigin,
            enablePhysics: enablePhysics,
            enableRipples: enableRipples,
            hdrBoost: hdrBoost
        ))
    }
}
