import SwiftUI

struct LiquidMetalStroke: View {
    let diameter: CGFloat
    let parameters: EffectParameters
    var highlightScale: CGFloat = 1.0
    @State private var start = Date()

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { timeline in
            let time = timeline.date.timeIntervalSince(start)
            let angleRad = parameters.noiseAngle * .pi / 180.0
            let bevelWidth: CGFloat = 1.0
            let innerDiameter = diameter - bevelWidth * 2

            // Gyroscope tilt → opposite XY offset (Apple Cash hologram style)
            let tiltX: Double = SharedMotionService.shared.currentRoll * 0.3
            let tiltY: Double = SharedMotionService.shared.currentPitch * 0.3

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
                // Outer bevel stroke
                Circle()
                    .strokeBorder(bevelGradient, lineWidth: bevelWidth)
                    .frame(width: diameter, height: diameter)

                // Inner liquid metal stroke
                Circle()
                    .strokeBorder(.white, lineWidth: parameters.strokeWidth)
                    .frame(width: innerDiameter, height: innerDiameter)
                    .colorEffect(
                        ShaderLibrary.liquidMetal(
                            .float2(Float(innerDiameter), Float(innerDiameter)),
                            .float(Float(time * parameters.animationSpeed)),
                            .float2(Float(tiltX), Float(tiltY)),
                            .float(Float(angleRad)),
                            .float(Float(parameters.noiseDensity)),
                            .float(Float(parameters.noiseContrast)),
                            .float(Float(parameters.noiseOctaves)),
                            .float(Float(parameters.noiseLacunarity)),
                            .float(Float(parameters.noisePersistence)),
                            .float(Float(parameters.chromaticAberration)),
                            .float(Float(parameters.highlightIntensity * highlightScale * SharedMotionService.shared.ambientScale)),
                            .float(Float(parameters.warmCoolBalance)),
                            .float(Float(parameters.hdrBoost))
                        )
                    )
                    .drawingGroup()
                    .allowedDynamicRange(.high)
            }
        }
        .frame(width: diameter, height: diameter)
    }
}

#Preview {
    LiquidMetalStroke(
        diameter: 82,
        parameters: PresetStyle.medium.makeParameters()
    )
    .background(.black)
}
