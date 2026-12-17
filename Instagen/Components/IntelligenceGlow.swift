import SwiftUI

// MARK: - Color Palette

enum GlowColorPalette: String, CaseIterable, Identifiable {
    case standard   // existing warm→white→cool
    case red        // red→light red for recording

    var id: String { rawValue }
}

// MARK: - IntelligenceGlow View Modifiers

extension View {
    @MainActor
    func intelligenceOverlay<S: Shape>(
        in shape: S,
        strokeWidth: CGFloat = 11,
        blurRadius: CGFloat = 5.3,
        isInside: Bool = true,
        segmentLength: CGFloat? = nil,
        extraBlur: CGFloat? = nil,
        loopDuration: TimeInterval? = nil,
        taperWidth: CGFloat = 0.38,
        glowIntensity: CGFloat = 1.4,
        waveAmplitude: CGFloat = 1.6,
        waveSpeed: CGFloat = 2.4,
        waveFrequency: CGFloat = 5.3,
        symmetricTaper: Bool = true,
        colorSpread: CGFloat = 0.26,
        coreBlur: CGFloat = 2.9,
        glareIntensity: CGFloat = 0.0,
        glareSize: CGFloat = 0.15,
        bloomTightness: CGFloat = 0.0,
        sparkleAmount: CGFloat = 0.0,
        breathingMode: Bool = false,
        shimmerPoints: Int = 1,
        breathingSpeed: CGFloat = 0.4,
        breathingMin: CGFloat = 0.5,
        breathingMax: CGFloat = 1.0,
        speedVariation: CGFloat = 0.0,
        speedVariationRate: CGFloat = 0.3,
        fillProgress: CGFloat? = nil,
        fillStartTime: Date? = nil,
        fillDuration: TimeInterval = 10,
        colorPalette: GlowColorPalette = .standard
    ) -> some View {
        overlay(
            IntelligenceGlowView(shape: shape, strokeWidth: strokeWidth, blurRadius: blurRadius, isInside: isInside, segmentLength: segmentLength, extraBlur: extraBlur, loopDuration: loopDuration, taperWidth: taperWidth, glowIntensity: glowIntensity, waveAmplitude: waveAmplitude, waveSpeed: waveSpeed, waveFrequency: waveFrequency, symmetricTaper: symmetricTaper, colorSpread: colorSpread, coreBlur: coreBlur, glareIntensity: glareIntensity, glareSize: glareSize, bloomTightness: bloomTightness, sparkleAmount: sparkleAmount, breathingMode: breathingMode, shimmerPoints: shimmerPoints, breathingSpeed: breathingSpeed, breathingMin: breathingMin, breathingMax: breathingMax, speedVariation: speedVariation, speedVariationRate: speedVariationRate, fillProgress: fillProgress, fillStartTime: fillStartTime, fillDuration: fillDuration, colorPalette: colorPalette)
        )
    }
}

extension InsettableShape {
    @MainActor
    func intelligenceStroke(
        strokeWidth: CGFloat = 1.0,
        blurRadius: CGFloat = 0.0,
        isInside: Bool = true,
        segmentLength: CGFloat? = 1.0,
        extraBlur: CGFloat? = -10.0,
        loopDuration: TimeInterval? = 5.97,
        taperWidth: CGFloat = 0.5,
        glowIntensity: CGFloat = 5.0,
        waveAmplitude: CGFloat = 0.0,
        waveSpeed: CGFloat = 0.0,
        waveFrequency: CGFloat = 1.0,
        symmetricTaper: Bool = true,
        colorSpread: CGFloat = 0.5,
        coreBlur: CGFloat = 20.0,
        glareIntensity: CGFloat = 3.0,
        glareSize: CGFloat = 0.5,
        bloomTightness: CGFloat = 1.0,
        sparkleAmount: CGFloat = 0.0,
        breathingMode: Bool = true,
        shimmerPoints: Int = 2,
        breathingSpeed: CGFloat = 2.0,
        breathingMin: CGFloat = 0.15,
        breathingMax: CGFloat = 1.0,
        speedVariation: CGFloat = 0.0,
        speedVariationRate: CGFloat = 0.25,
        fillProgress: CGFloat? = nil,
        fillStartTime: Date? = nil,
        fillDuration: TimeInterval = 10,
        colorPalette: GlowColorPalette = .standard
    ) -> some View {
        IntelligenceGlowView(shape: self, strokeWidth: strokeWidth, blurRadius: blurRadius, isInside: isInside, segmentLength: segmentLength, extraBlur: extraBlur, loopDuration: loopDuration, taperWidth: taperWidth, glowIntensity: glowIntensity, waveAmplitude: waveAmplitude, waveSpeed: waveSpeed, waveFrequency: waveFrequency, symmetricTaper: symmetricTaper, colorSpread: colorSpread, coreBlur: coreBlur, glareIntensity: glareIntensity, glareSize: glareSize, bloomTightness: bloomTightness, sparkleAmount: sparkleAmount, breathingMode: breathingMode, shimmerPoints: shimmerPoints, breathingSpeed: breathingSpeed, breathingMin: breathingMin, breathingMax: breathingMax, speedVariation: speedVariation, speedVariationRate: speedVariationRate, fillProgress: fillProgress, fillStartTime: fillStartTime, fillDuration: fillDuration, colorPalette: colorPalette)
            .allowsHitTesting(false)
    }
}

// MARK: - IntelligenceGlowView

struct IntelligenceGlowView<S: Shape>: View {
    let shape: S
    let strokeWidth: CGFloat
    let blurRadius: CGFloat
    let isInside: Bool
    let segmentLength: CGFloat?
    let extraBlur: CGFloat?
    let loopDuration: TimeInterval?
    let taperWidth: CGFloat
    let glowIntensity: CGFloat
    let waveAmplitude: CGFloat
    let waveSpeed: CGFloat
    let waveFrequency: CGFloat
    let symmetricTaper: Bool
    let colorSpread: CGFloat
    let coreBlur: CGFloat
    let glareIntensity: CGFloat
    let glareSize: CGFloat
    let bloomTightness: CGFloat
    let sparkleAmount: CGFloat
    let breathingMode: Bool
    let shimmerPoints: Int
    let breathingSpeed: CGFloat
    let breathingMin: CGFloat
    let breathingMax: CGFloat
    let speedVariation: CGFloat
    let speedVariationRate: CGFloat
    let fillProgress: CGFloat?
    let fillStartTime: Date?
    let fillDuration: TimeInterval
    let colorPalette: GlowColorPalette

    init(shape: S, strokeWidth: CGFloat = 11, blurRadius: CGFloat = 5.3, isInside: Bool = true,
         segmentLength: CGFloat? = nil, extraBlur: CGFloat? = nil,
         loopDuration: TimeInterval? = nil, taperWidth: CGFloat = 0.38,
         glowIntensity: CGFloat = 1.4, waveAmplitude: CGFloat = 1.6,
         waveSpeed: CGFloat = 2.4, waveFrequency: CGFloat = 5.3,
         symmetricTaper: Bool = true, colorSpread: CGFloat = 0.26,
         coreBlur: CGFloat = 2.9,
         glareIntensity: CGFloat = 0.0, glareSize: CGFloat = 0.15,
         bloomTightness: CGFloat = 0.0, sparkleAmount: CGFloat = 0.0,
         breathingMode: Bool = false,
         shimmerPoints: Int = 1,
         breathingSpeed: CGFloat = 0.4,
         breathingMin: CGFloat = 0.5,
         breathingMax: CGFloat = 1.0,
         speedVariation: CGFloat = 0.0,
         speedVariationRate: CGFloat = 0.3,
         fillProgress: CGFloat? = nil,
         fillStartTime: Date? = nil,
         fillDuration: TimeInterval = 10,
         colorPalette: GlowColorPalette = .standard) {
        self.shape = shape
        self.strokeWidth = strokeWidth
        self.blurRadius = blurRadius
        self.isInside = isInside
        self.segmentLength = segmentLength
        self.extraBlur = extraBlur
        self.loopDuration = loopDuration
        self.taperWidth = taperWidth
        self.glowIntensity = glowIntensity
        self.waveAmplitude = waveAmplitude
        self.waveSpeed = waveSpeed
        self.waveFrequency = waveFrequency
        self.symmetricTaper = symmetricTaper
        self.colorSpread = colorSpread
        self.coreBlur = coreBlur
        self.glareIntensity = glareIntensity
        self.glareSize = glareSize
        self.bloomTightness = bloomTightness
        self.sparkleAmount = sparkleAmount
        self.breathingMode = breathingMode
        self.shimmerPoints = shimmerPoints
        self.breathingSpeed = breathingSpeed
        self.breathingMin = breathingMin
        self.breathingMax = breathingMax
        self.speedVariation = speedVariation
        self.speedVariationRate = speedVariationRate
        self.fillProgress = fillProgress
        self.fillStartTime = fillStartTime
        self.fillDuration = fillDuration
        self.colorPalette = colorPalette
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    /// Fewer color steps for smaller views — saves GPU work without visible quality loss.
    private static func colorSteps(for size: CGSize) -> Int {
        let minDim = min(size.width, size.height)
        return max(20, min(60, Int(minDim / 3)))
    }

    private var outsideExpansion: CGFloat {
        let blurStroke = strokeWidth + 6
        return blurStroke / 2 + blurRadius + 2
    }

    var body: some View {
        GeometryReader { geo in
            let baseSize = geo.size
            // Desync animations: sin-hash of screen position gives well-distributed phase offsets
            let globalFrame = geo.frame(in: .global)
            let phaseOffset = CGFloat(
                sin(globalFrame.minX * 0.1 + globalFrame.minY * 0.07) * 0.5 + 0.5
            )

            if isInside {
                let perimeter = 2 * (baseSize.width + baseSize.height)
                let duration = loopDuration ?? calculateInsideLoopDuration(perimeter: perimeter)
                insideCanvas(size: baseSize, loopDuration: duration, phaseOffset: phaseOffset)
            } else {
                let duration = loopDuration ?? 2.0
                outsideCanvas(size: baseSize, loopDuration: duration, phaseOffset: phaseOffset)
                    .frame(width: baseSize.width + outsideExpansion * 2,
                           height: baseSize.height + outsideExpansion * 2)
                    .offset(x: -outsideExpansion, y: -outsideExpansion)
            }
        }
        .drawingGroup()
        .allowedDynamicRange(.high)
        .allowsHitTesting(false)
    }

    private func calculateInsideLoopDuration(perimeter: CGFloat) -> TimeInterval {
        let basePerimeter: CGFloat = 200
        let baseDuration: TimeInterval = 2.0
        let scaleFactor = max(1.0, perimeter / basePerimeter)
        return min(4.0, baseDuration * Double(scaleFactor) * 0.5)
    }

    // MARK: - Inside canvas: draw at edge, clip to shape so glow emanates inward

    private func insideCanvas(size: CGSize, loopDuration: TimeInterval, phaseOffset: CGFloat = 0) -> some View {
        TimelineView(.animation(minimumInterval: 1.0 / 15.0, paused: shouldPause)) { timeline in
            let now = timeline.date.timeIntervalSinceReferenceDate
            let rawProgress = CGFloat((now.truncatingRemainder(dividingBy: loopDuration)) / loopDuration)
            let progress = (rawProgress + phaseOffset).truncatingRemainder(dividingBy: 1.0)
            // Offset waveTime so each instance's breathing/sparkle cycle is desynchronized
            let waveTime = CGFloat(now) + phaseOffset * 10.0
            let timeFill = self.computeFillProgress(at: timeline.date)

            Canvas { context, canvasSize in
                let drawRect = CGRect(origin: .zero, size: canvasSize)
                guard drawRect.width > 0 && drawRect.height > 0 else { return }

                let path = shape.path(in: drawRect)
                let scale = Self.sizeScale(for: canvasSize)
                let steps = Self.colorSteps(for: canvasSize)
                drawSnakeGradient(context: context, path: path, progress: progress,
                                  waveTime: waveTime,
                                  extraBlur: extraBlur ?? -0.1,
                                  segmentLength: segmentLength ?? 1.0,
                                  computedFillProgress: timeFill,
                                  sizeScale: scale,
                                  colorSteps: steps)
            }
        }
        .clipShape(shape)
    }

    // MARK: - Outside canvas

    private func outsideCanvas(size: CGSize, loopDuration: TimeInterval, phaseOffset: CGFloat = 0) -> some View {
        TimelineView(.animation(minimumInterval: 1.0 / 15.0, paused: shouldPause)) { timeline in
            let now = timeline.date.timeIntervalSinceReferenceDate
            let rawProgress = CGFloat((now.truncatingRemainder(dividingBy: loopDuration)) / loopDuration)
            let progress = (rawProgress + phaseOffset).truncatingRemainder(dividingBy: 1.0)
            let waveTime = CGFloat(now) + phaseOffset * 10.0
            let timeFill = self.computeFillProgress(at: timeline.date)

            Canvas { context, canvasSize in
                let shapeRect = CGRect(
                    x: outsideExpansion,
                    y: outsideExpansion,
                    width: size.width,
                    height: size.height
                )
                let path = shape.path(in: shapeRect)
                let scale = Self.sizeScale(for: size)
                let steps = Self.colorSteps(for: size)
                drawSnakeGradient(context: context, path: path, progress: progress,
                                  waveTime: waveTime,
                                  extraBlur: extraBlur ?? -4,
                                  segmentLength: segmentLength ?? 0.95,
                                  computedFillProgress: timeFill,
                                  sizeScale: scale,
                                  colorSteps: steps)
            }
        }
    }

    private var shouldPause: Bool {
        reduceMotion || scenePhase != .active
    }

    /// Scale factor so the glow looks proportionally consistent across view sizes.
    /// Linear scaling: a 2x larger view gets 0.5x stroke/blur, maintaining proportional coverage.
    private static func sizeScale(for size: CGSize) -> CGFloat {
        let referenceMin: CGFloat = 130 // roughly gallery tile-sized
        let minDim = min(size.width, size.height)
        guard minDim > 0 else { return 1.0 }
        return referenceMin / minDim
    }

    /// When fillStartTime is set, compute fill progress from the timeline date (no external timer needed).
    private func computeFillProgress(at date: Date) -> CGFloat? {
        if let start = fillStartTime {
            let elapsed = date.timeIntervalSince(start)
            return CGFloat(min(1.0, max(0.0, elapsed / fillDuration)))
        }
        return nil  // falls through to fillProgress in drawSnakeGradient
    }

    // MARK: - Drawing

    private func drawSnakeGradient(context: GraphicsContext, path: Path, progress: CGFloat, waveTime: CGFloat, extraBlur: CGFloat, segmentLength: CGFloat, computedFillProgress: CGFloat? = nil, sizeScale: CGFloat = 1.0, colorSteps: Int = 60) {
        var effectiveSegmentLength: CGFloat
        var headPos: CGFloat

        if let fp = computedFillProgress ?? fillProgress {
            let clampedFP = max(0.001, min(1.0, fp))
            headPos = clampedFP
            effectiveSegmentLength = clampedFP
        } else if breathingMode {
            headPos = progress
            let breathT = (sin(waveTime * breathingSpeed) + 1.0) / 2.0
            effectiveSegmentLength = breathingMin + (breathingMax - breathingMin) * breathT
        } else {
            headPos = progress
            effectiveSegmentLength = segmentLength
        }

        // Speed variation — wobble headPos to create oscillating speed
        if speedVariation > 0 {
            headPos += speedVariation * sin(waveTime * speedVariationRate)
        }

        let pointCount = max(1, shimmerPoints)
        let perPointLength = effectiveSegmentLength / CGFloat(pointCount)

        for point in 0..<pointCount {
        let pointOffset = CGFloat(point) / CGFloat(pointCount)
        let pointTail = headPos + pointOffset - perPointLength
        let stepSize = perPointLength / CGFloat(colorSteps)

        for i in 0..<colorSteps {
            let t = CGFloat(i) / CGFloat(colorSteps - 1) // 0 = tail, 1 = head

            let segStart = pointTail + stepSize * CGFloat(i)
            let segEnd = pointTail + stepSize * CGFloat(i + 1) + 0.003

            let normStart = normalize(segStart)
            let normEnd = normalize(segEnd)

            // Get raw RGBA and compute brightness modifiers
            let (r, g, b, a): (CGFloat, CGFloat, CGFloat, CGFloat)
            switch colorPalette {
            case .standard:
                (r, g, b, a) = rawColorAt(t)
            case .red:
                (r, g, b, a) = rawRedColorAt(t)
            }

            var brightnessMult: CGFloat = 1.0
            var strokeBoost: CGFloat = 1.0

            // Glare hot spot — concentrated specular highlight at 70% toward head
            if glareIntensity > 0 {
                let glareCenter: CGFloat = 0.95
                let gs = max(0.02, glareSize)
                let dist = abs(t - glareCenter) / gs
                let glareFactor = max(0, 1.0 - dist * dist)
                let glareEffect = glareIntensity * glareFactor
                brightnessMult += glareEffect
                // Widen stroke at glare point for a visible hot spot
                strokeBoost += glareEffect * 0.5
            }

            // Sparkle shimmer — multiple sine frequencies for brushed metal grain
            let pathPos = normalize(pointTail + stepSize * CGFloat(i))
            if sparkleAmount > 0 {
                // Counter-rotate so sparkles stay fixed on the segment, not the perimeter
                let sparklePos = normalize(pathPos + headPos)
                let s1 = sin(sparklePos * 47 * 2 * .pi) * 0.5
                let s2 = sin(sparklePos * 73 * 2 * .pi) * 0.3
                let s3 = sin(sparklePos * 113 * 2 * .pi) * 0.2
                // Each frequency gets its own slow time pulse so sparkles twinkle individually
                let t1 = (sin(waveTime * 1.3 + sparklePos * 31) + 1.0) / 2.0
                let t2 = (sin(waveTime * 0.9 + sparklePos * 53) + 1.0) / 2.0
                let t3 = (sin(waveTime * 1.7 + sparklePos * 79) + 1.0) / 2.0
                let sparkle = s1 * t1 + s2 * t2 + s3 * t3
                let sparkleBoost = max(0, sparkle) * sparkleAmount * 2.0
                brightnessMult += sparkleBoost
                strokeBoost += sparkleBoost * 0.4
            }

            // Apply brightness to opacity (not RGB — body colors are already near-white)
            // This makes specular highlights visibly brighter/more intense
            let boostedA = min(1.0, a * glowIntensity * brightnessMult)
            let coreColor = Color(red: r * brightnessMult, green: g * brightnessMult, blue: b * brightnessMult).opacity(boostedA)
            let glowColor = Color(red: r * brightnessMult, green: g * brightnessMult, blue: b * brightnessMult).opacity(min(1.0, boostedA * 0.6))

            // Taper: symmetric (both ends thin) or original (tail thin, head thick)
            let taperFactor: CGFloat
            if symmetricTaper {
                let tw = max(0.01, taperWidth)
                let minFactor: CGFloat = 0.03
                if t < tw {
                    let ramp = Self.smoothStep(t / tw)
                    taperFactor = minFactor + (1.0 - minFactor) * ramp
                } else if t > 1.0 - tw {
                    let ramp = Self.smoothStep((1.0 - t) / tw)
                    taperFactor = minFactor + (1.0 - minFactor) * ramp
                } else {
                    taperFactor = 1.0
                }
            } else {
                taperFactor = taperWidth + (1.0 - taperWidth) * t
            }

            // Waviness: rotating sine-wave modulation (phase shifts with progress)
            let wavePhase = -waveTime * waveSpeed * 2.0 * .pi // absolute time → seamless loop
            let waveModulation = waveAmplitude * sizeScale * sin(pathPos * waveFrequency * 2.0 * .pi + wavePhase)

            let scaledStroke = strokeWidth * sizeScale
            let currentStroke = max(1, scaledStroke * taperFactor * strokeBoost + waveModulation)
            let currentBlurStroke = max(1, (scaledStroke * 2.0 + sizeScale) * taperFactor * strokeBoost + waveModulation)
            let currentBlur = max(0, (blurRadius + extraBlur) * sizeScale + abs(waveModulation) * 0.5)

            if normStart < normEnd {
                let trimmed = path.trimmedPath(from: normStart, to: normEnd)
                drawStroke(context: context, path: trimmed, core: coreColor, glow: glowColor,
                          stroke: currentStroke, blurStroke: currentBlurStroke, blur: currentBlur, sizeScale: sizeScale)
            } else {
                let part1 = path.trimmedPath(from: normStart, to: 1.0)
                drawStroke(context: context, path: part1, core: coreColor, glow: glowColor,
                          stroke: currentStroke, blurStroke: currentBlurStroke, blur: currentBlur, sizeScale: sizeScale)
                if normEnd > 0.001 {
                    let part2 = path.trimmedPath(from: 0, to: normEnd)
                    drawStroke(context: context, path: part2, core: coreColor, glow: glowColor,
                              stroke: currentStroke, blurStroke: currentBlurStroke, blur: currentBlur, sizeScale: sizeScale)
                }
            }
        }
        } // shimmer points
    }

    private func normalize(_ pos: CGFloat) -> CGFloat {
        var p = pos
        while p < 0 { p += 1 }
        while p > 1 { p -= 1 }
        return p
    }

    // MARK: - Standard color scheme: mostly white, warm tint at one taper, cool tint at the other

    /// Returns raw (r, g, b, a) so brightness can be modified by glare/sparkle before Color construction.
    private func rawColorAt(_ t: CGFloat) -> (r: CGFloat, g: CGFloat, b: CGFloat, a: CGFloat) {
        let ft = t  // Cool at head (t=1), warm at tail (t=0)
        let spread = max(0.01, colorSpread)

        let r: CGFloat, g: CGFloat, b: CGFloat
        var a: CGFloat = 1.0

        if ft < spread {
            // Warm zone: dark maroon → orange → warm white
            let lt = ft / spread
            if lt < 0.25 {
                let s = lt / 0.25
                r = Self.lerp(0.35, 0.90, s)
                g = Self.lerp(0.08, 0.28, s)
                b = Self.lerp(0.05, 0.06, s)
                a = Self.smoothStep(s)
            } else if lt < 0.55 {
                let s = (lt - 0.25) / 0.30
                r = Self.lerp(0.90, 1.0, s)
                g = Self.lerp(0.28, 0.68, s)
                b = Self.lerp(0.06, 0.25, s)
                a = 1.0
            } else {
                let s = (lt - 0.55) / 0.45
                r = 1.0
                g = Self.lerp(0.68, 0.94, s)
                b = Self.lerp(0.25, 0.82, s)
                a = 1.0
            }
        } else if ft < 0.5 {
            let lt = (ft - spread) / max(0.001, 0.5 - spread)
            r = 1.0
            g = Self.lerp(0.94, 1.0, lt)
            b = Self.lerp(0.82, 0.97, lt)
            a = 1.0
        } else if ft < 1.0 - spread {
            let lt = (ft - 0.5) / max(0.001, 0.5 - spread)
            r = Self.lerp(1.0, 0.92, lt)
            g = Self.lerp(1.0, 0.96, lt)
            b = 1.0
            a = 1.0
        } else {
            let lt = (ft - (1.0 - spread)) / spread
            if lt < 0.45 {
                let s = lt / 0.45
                r = Self.lerp(0.92, 0.45, s)
                g = Self.lerp(0.96, 0.72, s)
                b = 1.0
                a = 1.0
            } else if lt < 0.75 {
                let s = (lt - 0.45) / 0.30
                r = Self.lerp(0.45, 0.30, s)
                g = Self.lerp(0.72, 0.50, s)
                b = Self.lerp(1.0, 0.92, s)
                a = 1.0
            } else {
                let s = (lt - 0.75) / 0.25
                r = Self.lerp(0.30, 0.22, s)
                g = Self.lerp(0.50, 0.35, s)
                b = Self.lerp(0.92, 0.78, s)
                a = Self.smoothStep(1.0 - s)
            }
        }

        return (r, g, b, a)
    }

    // MARK: - Red color palette

    /// Red color palette for recording indicator — crimson tails fading to bright red body.
    private func rawRedColorAt(_ t: CGFloat) -> (r: CGFloat, g: CGFloat, b: CGFloat, a: CGFloat) {
        let spread = max(0.01, colorSpread)

        let r: CGFloat, g: CGFloat, b: CGFloat
        var a: CGFloat = 1.0

        if t < spread {
            // Tail taper: dark crimson → deep red (fading in)
            let lt = t / spread
            if lt < 0.3 {
                let s = lt / 0.3
                r = Self.lerp(0.25, 0.60, s)
                g = Self.lerp(0.02, 0.06, s)
                b = Self.lerp(0.02, 0.04, s)
                a = Self.smoothStep(s)
            } else {
                let s = (lt - 0.3) / 0.7
                r = Self.lerp(0.60, 0.95, s)
                g = Self.lerp(0.06, 0.15, s)
                b = Self.lerp(0.04, 0.10, s)
                a = 1.0
            }
        } else if t < 0.5 {
            // Body leading half: bright red → light pinkish-red
            let lt = (t - spread) / max(0.001, 0.5 - spread)
            r = Self.lerp(0.95, 1.0, lt)
            g = Self.lerp(0.15, 0.25, lt)
            b = Self.lerp(0.10, 0.18, lt)
            a = 1.0
        } else if t < 1.0 - spread {
            // Body trailing half: light pinkish-red → bright red
            let lt = (t - 0.5) / max(0.001, 0.5 - spread)
            r = Self.lerp(1.0, 0.95, lt)
            g = Self.lerp(0.25, 0.15, lt)
            b = Self.lerp(0.18, 0.10, lt)
            a = 1.0
        } else {
            // Head taper: light red → deep red → dark crimson (fading out)
            let lt = (t - (1.0 - spread)) / spread
            if lt < 0.7 {
                let s = lt / 0.7
                r = Self.lerp(0.95, 0.60, s)
                g = Self.lerp(0.15, 0.06, s)
                b = Self.lerp(0.10, 0.04, s)
                a = 1.0
            } else {
                let s = (lt - 0.7) / 0.3
                r = Self.lerp(0.60, 0.25, s)
                g = Self.lerp(0.06, 0.02, s)
                b = Self.lerp(0.04, 0.02, s)
                a = Self.smoothStep(1.0 - s)
            }
        }

        return (r, g, b, a)
    }

    private func drawStroke(context: GraphicsContext, path: Path, core: Color, glow: Color,
                           stroke: CGFloat, blurStroke: CGFloat, blur: CGFloat, sizeScale: CGFloat = 1.0) {
        let bt = bloomTightness

        // Wide outer glow layer for rich, diffused light
        if glowIntensity > 1.0 {
            var wideCtx = context
            let wideOpacity = Double(min(1.0, (glowIntensity - 1.0) * 0.35)) * Double(1.0 - bt * 0.9)
            wideCtx.opacity = wideOpacity
            let wideBlur = blur * 2.5 * (1.0 - bt * 0.8)
            let wideStroke = blurStroke * 2.0 * (1.0 - bt * 0.7)
            wideCtx.addFilter(.blur(radius: wideBlur))
            wideCtx.stroke(path, with: .color(glow), style: StrokeStyle(lineWidth: wideStroke, lineCap: .round))
        }

        // Standard glow layer — tighten blur and stroke, reduce opacity with bloom
        var blurContext = context
        let stdBlur = blur * (1.0 - bt * 0.7)
        let stdStroke = blurStroke * (1.0 - bt * 0.5)
        blurContext.opacity = Double(1.0 - bt * 0.4)
        blurContext.addFilter(.blur(radius: stdBlur))
        blurContext.stroke(path, with: .color(glow), style: StrokeStyle(lineWidth: stdStroke, lineCap: .round))

        // Core bright stroke — unchanged (the sharp specular line stays crisp)
        if coreBlur > 0 {
            var coreCtx = context
            coreCtx.addFilter(.blur(radius: coreBlur * sizeScale))
            coreCtx.stroke(path, with: .color(core), style: StrokeStyle(lineWidth: stroke, lineCap: .round))
        } else {
            context.stroke(path, with: .color(core), style: StrokeStyle(lineWidth: stroke, lineCap: .round))
        }
    }

    // MARK: - Helpers

    private static func smoothStep(_ t: CGFloat) -> CGFloat {
        let c = max(0, min(1, t))
        return c * c * (3 - 2 * c)
    }

    private static func lerp(_ a: CGFloat, _ b: CGFloat, _ t: CGFloat) -> CGFloat {
        return a + (b - a) * max(0, min(1, t))
    }
}

// MARK: - Preview

#Preview("IntelligenceGlow") {
    VStack(spacing: 50) {
        Text("Outside (Button)").foregroundColor(.white).font(.caption)
        ZStack {
            Circle()
                .fill(Color.gray.opacity(0.4))
                .frame(width: 56, height: 56)
            Circle()
                .intelligenceStroke(isInside: false)
                .frame(width: 56, height: 56)
        }
        .frame(width: 80, height: 80)

        Text("Inside (Thumbnail)").foregroundColor(.white).font(.caption)
        RoundedRectangle(cornerRadius: 8)
            .fill(Color.gray.opacity(0.4))
            .frame(width: 100, height: 140)
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .intelligenceStroke(isInside: true)
            )
    }
    .padding(60)
    .background(Color.black)
}
