//
//  ShimmerText.swift
//  Instagen
//
//  Reusable HDR shimmer text — a left-to-right glare sweep that
//  continuously slides across the text like light catching metal.
//  Uses `.allowedDynamicRange(.high)` so the glare peak exceeds
//  SDR white on supported displays.
//

import SwiftUI

struct ShimmerText: View {
    let text: String
    var font: Font = .system(size: 18, weight: .medium)
    var baseColor: Color = Color(red: 160/255, green: 160/255, blue: 160/255)
    var glareColor: Color = .white
    var hdrMultiplier: CGFloat = 2.5
    var duration: Double = 2.4
    var glareWidth: CGFloat = 0.35
    var pauseFraction: Double = 0.35

    @State private var phase: CGFloat = 0

    var body: some View {
        let totalCycleDuration = duration / (1.0 - pauseFraction)

        Text(text)
            .font(font)
            .foregroundStyle(baseColor)
            .overlay {
                GeometryReader { geo in
                    let w = geo.size.width
                    let bandW = w * glareWidth
                    // phase 0→1 maps to the glare sweeping from off-left to off-right
                    let startX = -bandW + phase * (w + bandW * 2)

                    LinearGradient(
                        stops: [
                            .init(color: .clear, location: 0),
                            .init(color: glareColor.opacity(0.3), location: 0.25),
                            .init(color: hdrWhite, location: 0.5),
                            .init(color: glareColor.opacity(0.3), location: 0.75),
                            .init(color: .clear, location: 1.0),
                        ],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                    .frame(width: bandW)
                    .offset(x: startX)
                    .blendMode(.plusLighter)
                }
                .mask {
                    Text(text)
                        .font(font)
                }
            }
            .compositingGroup()
            .allowedDynamicRange(.high)
            .onAppear { startAnimation(cycleDuration: totalCycleDuration) }
    }

    /// White pushed beyond SDR 1.0 for HDR bloom on the glare peak
    private var hdrWhite: Color {
        Color(
            red: min(1.0 * hdrMultiplier, 3.0),
            green: min(1.0 * hdrMultiplier, 3.0),
            blue: min(1.0 * hdrMultiplier, 3.0)
        )
    }

    private func startAnimation(cycleDuration: Double) {
        // Reset to start so the animation begins fresh
        phase = 0
        withAnimation(
            .easeInOut(duration: cycleDuration)
                .repeatForever(autoreverses: false)
        ) {
            phase = 1
        }
    }
}

// MARK: - Shimmer Effect Modifier

/// Applies the same HDR glare sweep as ShimmerText to any view,
/// preserving the view's existing style. Sweeps stack — rapid taps
/// produce multiple glare bands travelling in sequence. An auto-repeat
/// loop fires periodic sweeps; the loop timer resets on each trigger
/// change so auto and manual sweeps never collide.
struct ShimmerOverlay: ViewModifier {
    var trigger: Int
    var glareColor: Color = .white
    var hdrMultiplier: CGFloat = 2.5
    var sweepDuration: Double = 2.0
    var glareWidth: CGFloat = 0.35
    var pauseBetweenSweeps: Double = 1.5

    @State private var activeSweeps: [Int] = []
    @State private var sweepCounter: Int = 0
    @State private var loopTask: Task<Void, Never>?

    func body(content: Content) -> some View {
        content
            .overlay {
                ZStack {
                    ForEach(activeSweeps, id: \.self) { sweepID in
                        SweepBand(
                            glareColor: glareColor,
                            hdrWhite: hdrWhite,
                            sweepDuration: sweepDuration,
                            glareWidth: glareWidth,
                            onComplete: {
                                activeSweeps.removeAll { $0 == sweepID }
                            }
                        )
                    }
                }
                .mask { content }
            }
            .compositingGroup()
            .allowedDynamicRange(.high)
            .onAppear { startLoop() }
            .onChange(of: trigger) { _, _ in
                // Fire immediately and reset the auto-repeat timer
                loopTask?.cancel()
                addSweep()
                startLoop(afterDelay: sweepDuration + pauseBetweenSweeps)
            }
            .onDisappear { loopTask?.cancel() }
    }

    private var hdrWhite: Color {
        Color(
            red: min(1.0 * hdrMultiplier, 3.0),
            green: min(1.0 * hdrMultiplier, 3.0),
            blue: min(1.0 * hdrMultiplier, 3.0)
        )
    }

    private func addSweep() {
        sweepCounter += 1
        activeSweeps.append(sweepCounter)
    }

    private func startLoop(afterDelay initialDelay: Double = 0) {
        loopTask?.cancel()
        loopTask = Task { @MainActor in
            if initialDelay > 0 {
                try? await Task.sleep(for: .seconds(initialDelay))
                guard !Task.isCancelled else { return }
            }
            while !Task.isCancelled {
                addSweep()
                try? await Task.sleep(for: .seconds(sweepDuration + pauseBetweenSweeps))
            }
        }
    }
}

/// A single glare band that sweeps left-to-right then removes itself.
private struct SweepBand: View {
    let glareColor: Color
    let hdrWhite: Color
    let sweepDuration: Double
    let glareWidth: CGFloat
    let onComplete: () -> Void

    @State private var phase: CGFloat = 0

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let bandW = w * glareWidth
            let startX = -bandW + phase * (w + bandW * 2)

            LinearGradient(
                stops: [
                    .init(color: .clear, location: 0),
                    .init(color: glareColor.opacity(0.3), location: 0.25),
                    .init(color: hdrWhite, location: 0.5),
                    .init(color: glareColor.opacity(0.3), location: 0.75),
                    .init(color: .clear, location: 1.0),
                ],
                startPoint: .leading,
                endPoint: .trailing
            )
            .frame(width: bandW)
            .offset(x: startX)
            .blendMode(.plusLighter)
        }
        .onAppear {
            withAnimation(.easeOut(duration: sweepDuration)) {
                phase = 1
            }
            // Self-remove after the sweep finishes
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(sweepDuration + 0.05))
                onComplete()
            }
        }
    }
}

extension View {
    /// Applies an HDR shimmer glare sweep that runs continuously.
    /// Pass a changing `trigger` value to restart the sweep on demand.
    func shimmerEffect(trigger: Int = 0) -> some View {
        modifier(ShimmerOverlay(trigger: trigger))
    }
}
