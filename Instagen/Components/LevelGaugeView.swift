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
//  25% when the camera drifts off level again. The ring and
//  spikes rotate with the camera chrome (rotationAngle) as
//  the device crosses orientations; the line does NOT - it
//  answers to gravity only (see the body for why).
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

    /// The horizon line's own rotation, folded into
    /// [-90, 90] (a line has no head or tail, so 179 degrees
    /// is -1 degree). A function of the horizon ONLY - it
    /// deliberately does not contain rotationAngle.
    ///
    /// Sign (Jared's field test, 2026-12-19): the line must
    /// COUNTER-rotate the roll - when the device rolls
    /// clockwise by theta, gravity gives horizonAngle =
    /// +theta, and a line drawn at +theta on the screen
    /// rotates WITH the device (at twice the rate against
    /// the world, since the screen itself also turns). The
    /// line's on-screen angle has to be -horizonAngle.
    private var lineRotation: Double {
        var a = -motion.horizonAngle
        while a > 90 { a -= 180 }
        while a < -90 { a += 180 }
        return a
    }

    /// How far the line sits from the spikes, folded into
    /// [-90, 90]: zero when they line up. This is what the
    /// level latch watches. (In landscape the spikes have
    /// rotated with the chrome, so alignment is measured
    /// against them, not against the screen's horizontal.)
    private var deviation: Double {
        var a = -motion.horizonAngle - rotationAngle.degrees
        while a > 90 { a -= 180 }
        while a < -90 { a += 180 }
        return a
    }

    var body: some View {
        ZStack {
            // The anchored circle: ring and the two spikes.
            // This group rotates with the camera chrome as
            // the device crosses orientations.
            ZStack {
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
            }
            .rotationEffect(rotationAngle)
            .animation(.easeInOut, value: rotationAngle)
            // The horizon line, OUTSIDE the rotating group:
            // it answers to gravity only. It used to live
            // inside the group with the chrome angle folded
            // into its own counter-rotation; the group's
            // easeInOut and the line's 0.08s linear ran at
            // different rates, so every orientation change
            // dragged the line around with the circle for a
            // few frames before it settled back (Jared's
            // video, 2026-12-19). Outside the group there is
            // nothing to settle: gravity is continuous
            // through an orientation step, so the line
            // simply never moves.
            Capsule()
                .fill(Color.white)
                .frame(width: 52, height: 2)
                .rotationEffect(.degrees(lineRotation))
                .animation(.linear(duration: 0.08), value: lineRotation)
        }
        .frame(width: 92, height: 64)
        .opacity(opacity)
        .onAppear { motion.retain() }
        .onDisappear { motion.release() }
        .onChange(of: deviation) { _, angle in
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
