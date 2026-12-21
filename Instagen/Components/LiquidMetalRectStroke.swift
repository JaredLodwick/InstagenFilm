import SwiftUI

struct LiquidMetalRectStroke: View {
    let width: CGFloat
    let height: CGFloat
    let cornerRadius: CGFloat
    var bottomCornerRadius: CGFloat? = nil
    var notchDepth: CGFloat = 0
    var notchWidthFraction: CGFloat = 0.65
    var outerHalfWidth: CGFloat = 155
    var innerHalfWidth: CGFloat = 90
    var leftNotchDepth: CGFloat = 0
    var leftOuterHalfHeight: CGFloat = 20
    var leftInnerHalfHeight: CGFloat = 5
    var rightNotchDepth: CGFloat = 0
    var rightOuterHalfHeight: CGFloat = 20
    var rightInnerHalfHeight: CGFloat = 5
    let parameters: EffectParameters
    var disableGyro: Bool = false
    @State private var start = Date()

    var body: some View {
        let resolvedBottom = bottomCornerRadius ?? cornerRadius

        TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { timeline in
            let time = timeline.date.timeIntervalSince(start)
            let angleRad = parameters.noiseAngle * .pi / 180.0
            let bevelWidth: CGFloat = 1.0
            let innerWidth = width - bevelWidth * 2
            let innerHeight = height - bevelWidth * 2

            // Gyroscope tilt → opposite XY offset (Apple Cash hologram style)
            let tiltX: Double = disableGyro ? 0 : SharedMotionService.shared.currentRoll * 0.3
            let tiltY: Double = disableGyro ? 0 : SharedMotionService.shared.currentPitch * 0.3

            // Bevel gradient — light/dark sides tied to noise angle
            let bevelGradient = LinearGradient(
                colors: [Color(white: 0.15), Color(white: 0.03)],
                startPoint: UnitPoint(
                    x: 0.5 + cos(angleRad) * 0.5,
                    y: 0.5 + sin(angleRad) * 0.5
                ),
                endPoint: UnitPoint(
                    x: 0.5 - cos(angleRad) * 0.5,
                    y: 0.5 - sin(angleRad) * 0.5
                )
            )

            ZStack {
                // Outer bevel stroke — always uses ViewfinderNotchedShape
                // (when notchDepth == 0, it renders as a plain rounded rect)
                ViewfinderNotchedShape(
                    cornerRadius: cornerRadius,
                    bottomCornerRadius: resolvedBottom,
                    notchDepth: notchDepth,
                    notchWidthFraction: notchWidthFraction,
                    outerHalfWidth: outerHalfWidth,
                    innerHalfWidth: innerHalfWidth,
                    leftNotchDepth: leftNotchDepth,
                    leftOuterHalfHeight: leftOuterHalfHeight,
                    leftInnerHalfHeight: leftInnerHalfHeight,
                    rightNotchDepth: rightNotchDepth,
                    rightOuterHalfHeight: rightOuterHalfHeight,
                    rightInnerHalfHeight: rightInnerHalfHeight
                )
                .strokeBorder(bevelGradient, lineWidth: bevelWidth)
                .frame(width: width, height: height)

                // Inner liquid metal stroke
                ViewfinderNotchedShape(
                    cornerRadius: max(0, cornerRadius - bevelWidth),
                    bottomCornerRadius: max(0, resolvedBottom - bevelWidth),
                    notchDepth: max(0, notchDepth - bevelWidth),
                    notchWidthFraction: notchWidthFraction,
                    outerHalfWidth: outerHalfWidth,
                    innerHalfWidth: innerHalfWidth,
                    leftNotchDepth: max(0, leftNotchDepth - bevelWidth),
                    leftOuterHalfHeight: leftOuterHalfHeight,
                    leftInnerHalfHeight: leftInnerHalfHeight,
                    rightNotchDepth: max(0, rightNotchDepth - bevelWidth),
                    rightOuterHalfHeight: rightOuterHalfHeight,
                    rightInnerHalfHeight: rightInnerHalfHeight
                )
                .strokeBorder(.white, lineWidth: parameters.strokeWidth)
                .frame(width: innerWidth, height: innerHeight)
                .colorEffect(
                    ShaderLibrary.liquidMetal(
                        .float2(Float(innerWidth), Float(innerHeight)),
                        .float(Float(time * parameters.animationSpeed)),
                        .float2(Float(tiltX), Float(tiltY)),
                        .float(Float(angleRad)),
                        .float(Float(parameters.noiseDensity)),
                        .float(Float(parameters.noiseContrast)),
                        .float(Float(parameters.noiseOctaves)),
                        .float(Float(parameters.noiseLacunarity)),
                        .float(Float(parameters.noisePersistence)),
                        .float(Float(parameters.chromaticAberration)),
                        .float(Float(parameters.highlightIntensity * SharedMotionService.shared.ambientScale)),
                        .float(Float(parameters.warmCoolBalance)),
                        .float(Float(parameters.hdrBoost))
                    )
                )
                .drawingGroup()
                .allowedDynamicRange(.high)
            }
        }
        .frame(width: width, height: height)
    }
}

#Preview {
    LiquidMetalRectStroke(
        width: 300,
        height: 400,
        cornerRadius: 36,
        parameters: PresetStyle.light.makeParameters()
    )
    .background(.black)
}
