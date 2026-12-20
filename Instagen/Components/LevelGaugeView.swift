//
//  LevelGaugeView.swift
//  InstagenFilm
//
//  The viewfinder level (Jared, field test 2026-12-19): a
//  faint ring at the centre of the viewfinder with a short
//  spike poking out of each side, and a line inside the ring
//  that stays parallel to the horizon - it counter-rotates
//  against the device's roll, fed by SharedMotionService's
//  gravity-derived horizon angle. When the line lines up
//  with the spikes, the gauge brightens from 25% to 50%
//  opacity, ticks a haptic, and fades away; it returns at
//  25% when the camera drifts off level again. The whole
//  gauge rotates with the camera chrome (rotationAngle), so
//  it reads the same in landscape as in portrait.
//

import SwiftUI

struct LevelGaugeView: View {
    /// The chrome rotation for the current orientation, the
    /// same angle the camera screen applies to its controls.
    var rotationAngle: Angle

    /// Explicit internal init: the private stored
    /// properties below would otherwise make the
    /// memberwise initializer private too.
    init(rotationAngle: Angle) {
        self.rotationAngle = rotationAngle
    }

    private var motion = SharedMotionService.shared

    /// 0.25 at rest, 0.5 for the aligned moment, then 0
    /// while the camera stays level.
    @State private var opacity: Double = 0.25
    /// Latched once level is celebrated, until the camera is
    /// clearly off level again (hysteresis, so the boundary
    /// does not flicker or re-fire the haptic).
    @State private var levelLatch = false
    /// Celebration counter: a scheduled fade only lands if
    /// its celebration is still the latest.
    @State private var celebration = 0

    /// The inner line's rotation in the gauge's own
    /// (chrome-rotated) frame, folded into [-90, 90]: a line
    /// has no head or tail, so 179 degrees is -1 degree.
    ///
    /// Sign fix (Jared's field test, 2026-12-19): the line
    /// must COUNTER-rotate the roll - when the device rolls
    /// clockwise by theta, gravity gives horizonAngle =
    /// +theta, and a line drawn at +theta on the screen
    /// rotates WITH the device (at twice the rate against
    /// the world, since the screen itself also turns). The
    /// line's total on-screen angle has to be -horizonAngle;
    /// the gauge frame already contributes rotationAngle,
    /// so the line takes the negative of the sum. The old
    /// formula composed to +horizonAngle - the line chased
    /// the device instead of holding the horizon.
    private var lineAngle: Double {
        var a = -motion.horizonAngle - rotationAngle.degrees
        while a > 90 { a -= 180 }
        while a < -90 { a += 180 }
        return a
    }

    var body: some View {
        ZStack {
            // The fixed reference: ring and the two spikes.
            Circle()
                .strokeBorder(Color.white, lineWidth: 1.5)
                .frame(width: 64, height: 64)
            Capsule()
                .fill(Color.white)
                .frame(width: 14, height: 2)
                .offset(x: -39)
            Capsule()
                .fill(Color.white)
                .frame(width: 14, height: 2)
                .offset(x: 39)
            // The horizon line.
            Capsule()
                .fill(Color.white)
                .frame(width: 52, height: 2)
                .rotationEffect(.degrees(lineAngle))
                .animation(.linear(duration: 0.08), value: lineAngle)
        }
        .frame(width: 92, height: 64)
        .opacity(opacity)
        .rotationEffect(rotationAngle)
        .animation(.easeInOut, value: rotationAngle)
        .onAppear { motion.retain() }
        .onDisappear { motion.release() }
        .onChange(of: lineAngle) { _, angle in
            let off = abs(angle)
            if !levelLatch, off <= 1.5 {
                // Level: brighten, tick, fade away.
                levelLatch = true
                celebration += 1
                let mine = celebration
                let generator = UIImpactFeedbackGenerator(style: .light)
                generator.prepare()
                generator.impactOccurred()
                withAnimation(.easeOut(duration: 0.15)) { opacity = 0.5 }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                    guard levelLatch, celebration == mine else { return }
                    withAnimation(.easeOut(duration: 0.7)) { opacity = 0 }
                }
            } else if levelLatch, off > 2.5 {
                // Clearly off level again: come back, faint.
                levelLatch = false
                withAnimation(.easeIn(duration: 0.3)) { opacity = 0.25 }
            }
        }
    }
}
