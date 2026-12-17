//
//  ZoomSlider.swift
//  Instagen
//

import SwiftUI
import UIKit

// MARK: - Momentum Animator

final class ZoomMomentumAnimator {
    private var displayLink: CADisplayLink?
    private var velocity: CGFloat = 0
    private var zoom: CGFloat = 0
    private let minZoom: CGFloat
    private let maxZoom: CGFloat
    private let friction: CGFloat = 0.96
    private var onUpdate: ((CGFloat) -> Void)?
    private var onPresetCheck: ((CGFloat) -> Void)?
    private var onComplete: (() -> Void)?

    init(minZoom: CGFloat, maxZoom: CGFloat) {
        self.minZoom = minZoom
        self.maxZoom = maxZoom
    }

    func start(velocity: CGFloat, fromZoom: CGFloat,
               onUpdate: @escaping (CGFloat) -> Void,
               onPresetCheck: ((CGFloat) -> Void)? = nil,
               onComplete: (() -> Void)? = nil) {
        stop()
        self.velocity = velocity
        self.zoom = fromZoom
        self.onUpdate = onUpdate
        self.onPresetCheck = onPresetCheck
        self.onComplete = onComplete
        let link = CADisplayLink(target: self, selector: #selector(tick))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    func stop() {
        displayLink?.invalidate()
        displayLink = nil
    }

    @objc private func tick() {
        velocity *= friction
        zoom += velocity

        if zoom <= minZoom {
            zoom = minZoom
            velocity = 0
        } else if zoom >= maxZoom {
            zoom = maxZoom
            velocity = 0
        }

        if abs(velocity) < 0.001 {
            stop()
            onComplete?()
            return
        }

        onUpdate?(zoom)
        onPresetCheck?(zoom)
    }
}

// MARK: - Animatable Canvas Wrapper

private struct AnimatableCanvas: View, Animatable {
    var scale: CGFloat
    let renderer: (CGFloat, inout GraphicsContext, CGSize) -> Void

    var animatableData: CGFloat {
        get { scale }
        set { scale = newValue }
    }

    var body: some View {
        Canvas { context, size in
            renderer(scale, &context, size)
        }
    }
}

struct ZoomSliderLabel: View {
    let zoom: CGFloat

    var body: some View {
        Text(label)
            .font(.system(size: 16, weight: .bold, design: .rounded))
            .foregroundColor(.orange)
    }

    private var label: String {
        if zoom < 1.0 {
            return String(format: "%.1fx", zoom)
        } else if abs(zoom - round(zoom)) < 0.05 {
            return "\(Int(round(zoom)))x"
        } else {
            return String(format: "%.1fx", zoom)
        }
    }
}

struct ZoomSlider<C: CameraCoordinating & ObservableObject>: View {
    @ObservedObject var camera: C
    @Binding var isExpanded: Bool
    var showLabel: Bool = true

    // Drag state
    @State private var isDragging = false
    @State private var dragStartZoom: CGFloat = 1.0
    @State private var zoomChanged = false
    @State private var lastCrossedPreset: CGFloat? = nil
    @State private var selectionFeedback = UISelectionFeedbackGenerator()
    @Binding var closeTimer: DispatchWorkItem?

    // Local display zoom — decoupled from camera hardware for instant UI response.
    @State private var displayZoom: CGFloat? = nil

    // Momentum
    @State private var momentum = ZoomMomentumAnimator(minZoom: 0.5, maxZoom: 25.0)

    // Throttle camera updates during momentum
    @State private var lastCameraUpdateTime: CFTimeInterval = 0
    private let cameraUpdateInterval: CFTimeInterval = 1.0 / 30.0

    // Notch pop: tracks when each notch index last crossed center.
    // Only notches that have PASSED center get entries — leading notches stay default.
    @State private var notchPopTimes: [Int: CFTimeInterval] = [:]
    @State private var lastCenterNotch: Int = -1
    private let popDuration: CFTimeInterval = 0.25

    // Appear animation: 0 = collapsed, 1 = fully grown
    @State private var appearProgress: CGFloat = 0

    // Ruler geometry
    private let notchWidth: CGFloat = 2.5
    private let notchGap: CGFloat = 2.5
    private let normalHeight: CGFloat = 11
    private let lensHeight: CGFloat = 16
    private let indicatorHeight: CGFloat = 22
    private let zoomPerNotch: CGFloat = 0.1
    private let rulerHeight: CGFloat = 32
    private let notchWidthFraction: CGFloat = 0.54
    private let fadeWidth: CGFloat = 24

    private let normalWhite: CGFloat = 0.294       // #4B4B4B
    private let accentWhite: CGFloat = 185.0 / 255  // #B9B9B9
    private let popWhite: CGFloat = 250.0 / 255     // #FAFAFA

    private let minZoom: CGFloat = 0.5
    private let maxZoom: CGFloat = 25.0

    private var notchStep: CGFloat { notchWidth + notchGap }

    private var currentZoom: CGFloat {
        let raw = displayZoom ?? camera.currentZoomLevel
        return max(minZoom, min(maxZoom, raw))
    }

    private func zoomLabel(_ zoom: CGFloat) -> String {
        if zoom < 1.0 {
            return String(format: "%.1fx", zoom)
        } else if abs(zoom - round(zoom)) < 0.05 {
            return "\(Int(round(zoom)))x"
        } else {
            return String(format: "%.1fx", zoom)
        }
    }

    /// Record pop times for notches that just crossed center.
    private func updateNotchPops(for zoom: CGFloat) {
        let centerIdx = Int(round((zoom - minZoom) / zoomPerNotch))
        guard centerIdx != lastCenterNotch else { return }

        if lastCenterNotch >= 0 {
            var pops = notchPopTimes
            let now = CACurrentMediaTime()
            let lo = min(lastCenterNotch, centerIdx)
            let hi = max(lastCenterNotch, centerIdx)
            for idx in lo..<hi {
                pops[idx] = now
            }
            // Remove expired entries
            let cutoff = now - popDuration - 0.1
            pops = pops.filter { $0.value > cutoff }
            notchPopTimes = pops
        }

        lastCenterNotch = centerIdx
    }

    var body: some View {
        GeometryReader { geo in
            let visibleWidth = geo.size.width * notchWidthFraction
            let zoom = currentZoom

            ZStack {
                if showLabel {
                    Text(zoomLabel(zoom))
                        .font(.system(size: 16, weight: .bold, design: .rounded))
                        .foregroundColor(.orange)
                        .offset(y: -rulerHeight / 2 - 10)
                        .opacity(Double(appearProgress))
                }

                rulerCanvas(visibleWidth: visibleWidth, zoom: zoom, scale: appearProgress)

                RoundedRectangle(cornerRadius: notchWidth / 2)
                    .fill(Color.orange)
                    .frame(width: notchWidth, height: indicatorHeight * appearProgress)
            }
            .frame(width: visibleWidth, height: rulerHeight + 24)
            .frame(width: geo.size.width, height: rulerHeight + 100)
            .contentShape(Rectangle())
            .allowsHitTesting(!camera.isUsingFrontCamera)
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        closeTimer?.cancel()
                        closeTimer = nil
                        momentum.stop()
                        if !isDragging {
                            isDragging = true
                            dragStartZoom = currentZoom
                            zoomChanged = false
                            selectionFeedback.prepare()
                        }
                        let deltaZoom = -value.translation.width / notchStep * zoomPerNotch
                        let newZoom = max(minZoom, min(maxZoom, dragStartZoom + deltaZoom))
                        if abs(newZoom - dragStartZoom) > 0.05 {
                            zoomChanged = true
                        }
                        displayZoom = newZoom
                        camera.setZoomLevel(newZoom)
                        updateNotchPops(for: newZoom)
                        checkPresetCrossing(zoom: newZoom)
                    }
                    .onEnded { value in
                        isDragging = false
                        lastCrossedPreset = nil

                        let flickPts = value.predictedEndTranslation.width - value.translation.width
                        let flickZoom = -flickPts / notchStep * zoomPerNotch
                        let initialVelocity = flickZoom * (1.0 - 0.96)
                        let currentDisplayZoom = displayZoom ?? camera.currentZoomLevel
                        if abs(initialVelocity) > 0.002 {
                            momentum.start(
                                velocity: initialVelocity,
                                fromZoom: currentDisplayZoom,
                                onUpdate: { zoom in
                                    displayZoom = zoom
                                    updateNotchPops(for: zoom)
                                    let now = CACurrentMediaTime()
                                    if now - lastCameraUpdateTime >= cameraUpdateInterval {
                                        lastCameraUpdateTime = now
                                        camera.setZoomLevel(zoom)
                                    }
                                },
                                onPresetCheck: { zoom in checkPresetCrossing(zoom: zoom) },
                                onComplete: {
                                    if let final_ = displayZoom {
                                        camera.setZoomLevel(final_)
                                        AppLogger.shared.log(.debug, "Camera", "Zoom slider set to \(String(format: "%.1f", final_))")
                                    }
                                    displayZoom = nil
                                }
                            )
                        } else {
                            AppLogger.shared.log(.debug, "Camera", "Zoom slider set to \(String(format: "%.1f", currentDisplayZoom))")
                            displayZoom = nil
                        }

                        let delay: Double = zoomChanged ? 2.0 : 3.0
                        let item = DispatchWorkItem {
                            withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
                                isExpanded = false
                            }
                        }
                        closeTimer = item
                        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
                    }
            )
            .frame(width: geo.size.width, height: rulerHeight + 24)
        }
        .frame(height: rulerHeight + 24)
        .onAppear {
            selectionFeedback.prepare()
            lastCenterNotch = Int(round((currentZoom - minZoom) / zoomPerNotch))
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                withAnimation(.spring(response: 0.3, dampingFraction: 0.75)) {
                    appearProgress = 1
                }
            }
        }
        .onChange(of: isExpanded) { _, expanded in
            if !expanded {
                withAnimation(.spring(response: 0.3, dampingFraction: 0.75)) {
                    appearProgress = 0
                }
            }
        }
        .onChange(of: camera.currentZoomLevel) { _, _ in
            // Handle zoom changes from CameraFooterView's drag gesture
            // (which bypasses ZoomSlider's own gesture callbacks)
            if displayZoom == nil {
                updateNotchPops(for: currentZoom)
            }
        }
    }

    @ViewBuilder
    private func rulerCanvas(visibleWidth: CGFloat, zoom: CGFloat, scale: CGFloat) -> some View {
        let lensFactors = camera.zoomPresets.map { $0.factor }
        let fade = fadeWidth
        let popTimes = notchPopTimes
        let popDur = popDuration

        // TimelineView guarantees continuous redraws so pop decay animates
        // even after interaction stops. Runs only while slider is visible.
        TimelineView(.animation) { _ in
            let drawTime = CACurrentMediaTime()

            AnimatableCanvas(scale: scale) { scale, context, size in
                let centerX = size.width / 2
                let centerY = size.height / 2
                let halfWidth = size.width / 2

                let halfVisible = Int(ceil(visibleWidth / notchStep / 2)) + 2
                let currentNotchIndex = (zoom - minZoom) / zoomPerNotch
                let currentCenterIdx = Int(round(currentNotchIndex))

                let firstIndex = max(0, Int(floor(currentNotchIndex)) - halfVisible)
                let lastIndex = min(Int((maxZoom - minZoom) / zoomPerNotch), Int(ceil(currentNotchIndex)) + halfVisible)

                for i in firstIndex...lastIndex {
                    let notchZoom = minZoom + CGFloat(i) * zoomPerNotch
                    let offsetFromCenter = (CGFloat(i) - currentNotchIndex) * notchStep
                    let x = centerX + offsetFromCenter

                    // Edge fade
                    let distFromEdge = halfWidth - abs(offsetFromCenter)
                    if distFromEdge <= 0 { continue }
                    let alpha: CGFloat = distFromEdge < fade ? distFromEdge / fade : 1.0

                    // Base style
                    let isLens = lensFactors.contains { abs($0 - notchZoom) < 0.02 }
                    let isAccent = isLens || abs(notchZoom - notchZoom.rounded()) < 0.02
                    let baseH: CGFloat = isLens ? lensHeight : normalHeight
                    let baseWhite: CGFloat = isAccent ? accentWhite : normalWhite

                    // Pop effect — only for notches that have crossed center (trailing side)
                    let h: CGFloat
                    let white: CGFloat

                    if i == currentCenterIdx {
                        h = indicatorHeight * scale
                        white = popWhite
                    } else if let popTime = popTimes[i] {
                        let elapsed = drawTime - popTime
                        let t = min(1, CGFloat(elapsed / popDur))
                        h = (indicatorHeight + (baseH - indicatorHeight) * t) * scale
                        white = popWhite + (baseWhite - popWhite) * t
                    } else {
                        h = baseH * scale
                        white = baseWhite
                    }

                    let rect = CGRect(x: x - notchWidth / 2, y: centerY - h / 2, width: notchWidth, height: h)
                    let path = Path(roundedRect: rect, cornerRadius: notchWidth / 2)
                    context.fill(path, with: .color(Color(white: white).opacity(alpha)))
                }
            }
        }
        .frame(width: visibleWidth, height: rulerHeight)
    }

    private func checkPresetCrossing(zoom: CGFloat) {
        let presetValues: [CGFloat] = camera.zoomPresets.map { $0.factor }
        for preset in presetValues {
            if abs(zoom - preset) < 0.08 {
                if lastCrossedPreset != preset {
                    lastCrossedPreset = preset
                    selectionFeedback.selectionChanged()
                    selectionFeedback.prepare()
                }
                return
            }
        }
        if lastCrossedPreset != nil, !presetValues.contains(where: { abs(zoom - $0) < 0.15 }) {
            lastCrossedPreset = nil
        }
    }
}
