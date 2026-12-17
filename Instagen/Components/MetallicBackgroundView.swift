import SwiftUI

struct MetallicBackgroundView: View {
    let parameters: EffectParameters
    @Environment(\.displayScale) private var displayScale: CGFloat

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { timeline in
            let time = timeline.date.timeIntervalSinceReferenceDate

            // Gyroscope tilt → opposite XY offset (slides highlight over surface)
            let tiltX: Double = SharedMotionService.shared.currentRoll * 0.2
            let tiltY: Double = SharedMotionService.shared.currentPitch * 0.2

            // Gradient direction from gradient angle
            let angleRad = parameters.gradientAngle * .pi / 180.0
            let gradDirX = cos(angleRad)
            let gradDirY = sin(angleRad)

            GeometryReader { geo in
                let w = geo.size.width
                let h = geo.size.height

                Rectangle()
                    .fill(.black)
                    .colorEffect(
                        ShaderLibrary.metallicBg(
                            .float2(Float(w), Float(h)),
                            .float2(Float(gradDirX), Float(gradDirY)),
                            .float(Float(parameters.chromaticAberration)),
                            .float(Float(time)),
                            .float(Float(displayScale)),
                            .float(Float(parameters.bgNoiseScale)),
                            .float(Float(parameters.bgHighlightIntensity * SharedMotionService.shared.ambientScale)),
                            .float(Float(parameters.bgHighlightWidth)),
                            .float(Float(parameters.bgNoiseSpeed)),
                            .float2(Float(tiltX), Float(tiltY)),
                            .float(Float(parameters.bgHdrBoost))
                        )
                    )
                    .drawingGroup()
                    .allowedDynamicRange(.high)
            }
        }
    }
}

#Preview {
    MetallicBackgroundView(
        parameters: EffectParameters()
    )
    .frame(width: 800, height: 800)
}
