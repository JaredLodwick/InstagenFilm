//
//  ManualControlsPanel.swift
//  Instagen
//
//  The manual camera panel: exposure (EV compensation in
//  auto, ISO + shutter in manual), focus (tap-to-focus in
//  auto, lens position in manual) and white balance (auto,
//  or locked to a temperature). Everything here steers the
//  hardware through the orchestrator; nothing touches the
//  RAW pipeline - manual settings change the negative the
//  engine develops, never the development itself.
//

import SwiftUI

struct ManualControlsPanel<C: CameraCoordinating & ObservableObject>: View {
    @ObservedObject var camera: C
    var onClose: () -> Void

    private enum Tab {
        case exposure, focus, whiteBalance
    }

    @State private var tab: Tab = .exposure

    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 8) {
                tabButton(.exposure, "EXP")
                tabButton(.focus, "FOCUS")
                tabButton(.whiteBalance, "WB")
                Spacer()
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(.white.opacity(0.8))
                        .frame(width: 28, height: 28)
                }
                .accessibilityLabel("Close manual controls")
            }

            switch tab {
            case .exposure: exposureSection
            case .focus: focusSection
            case .whiteBalance: whiteBalanceSection
            }
        }
        .padding(14)
        .background(SettingsGroupBg())
        .padding(.horizontal, 10)
    }

    // MARK: Sections

    private var exposureSection: some View {
        VStack(spacing: 10) {
            HStack {
                Text("Exposure")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                Spacer()
                modeToggle(isManual: camera.manualExposureEnabled) {
                    camera.setManualExposureEnabled($0)
                }
            }
            if camera.manualExposureEnabled {
                labelledSlider(
                    label: "ISO",
                    valueText: "\(Int(camera.manualISO.rounded()))",
                    binding: Binding(
                        get: { log2(max(Double(camera.manualISO), 1)) },
                        set: { newValue in
                            camera.manualISO = Float(pow(2.0, newValue).rounded())
                            camera.applyManualExposure()
                        }),
                    range: log2(Double(camera.manualISORange.lowerBound))...log2(Double(camera.manualISORange.upperBound)))
                labelledSlider(
                    label: "Shutter",
                    valueText: shutterText(camera.manualShutterSeconds),
                    binding: Binding(
                        get: { log2(max(camera.manualShutterSeconds, 0.0001)) },
                        set: { newValue in
                            camera.manualShutterSeconds = pow(2.0, newValue)
                            camera.applyManualExposure()
                        }),
                    range: log2(camera.manualShutterRange.lowerBound)...log2(camera.manualShutterRange.upperBound))
            } else {
                labelledSlider(
                    label: "EV",
                    valueText: String(format: "%+.1f", camera.exposureBias),
                    binding: Binding(
                        get: { Double(camera.exposureBias) },
                        set: { camera.setExposureBias(Float($0)) }),
                    range: Double(camera.exposureBiasRange.lowerBound)...Double(camera.exposureBiasRange.upperBound),
                    step: 0.1)
            }
        }
    }

    private var focusSection: some View {
        VStack(spacing: 10) {
            HStack {
                Text("Focus")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                Spacer()
                modeToggle(isManual: camera.manualFocusEnabled) {
                    camera.setManualFocusEnabled($0)
                }
            }
            if camera.manualFocusEnabled {
                labelledSlider(
                    label: "Lens",
                    valueText: lensText(camera.manualLensPosition),
                    binding: Binding(
                        get: { Double(camera.manualLensPosition) },
                        set: { newValue in
                            camera.manualLensPosition = Float(newValue)
                            camera.applyManualFocus()
                        }),
                    range: 0...1)
                HStack {
                    Text("Near")
                    Spacer()
                    Text("Far")
                }
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.white.opacity(0.5))
                .padding(.horizontal, 62)
            } else {
                Text("Tap the viewfinder to focus. Long-press to lock focus and exposure.")
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.65))
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var whiteBalanceSection: some View {
        VStack(spacing: 10) {
            HStack {
                Text("White balance")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                Spacer()
                modeToggle(isManual: camera.manualWBEnabled) {
                    camera.setManualWBEnabled($0)
                }
            }
            if camera.manualWBEnabled {
                labelledSlider(
                    label: "Temp",
                    valueText: "\(Int(camera.wbTemperature.rounded()))K",
                    binding: Binding(
                        get: { Double(camera.wbTemperature) },
                        set: { newValue in
                            camera.wbTemperature = Float(newValue)
                            camera.applyManualWB()
                        }),
                    range: 2500...8000,
                    step: 50)
            } else {
                Text("Auto white balance. Manual locks the balance to a temperature: the negative records it and the stock grades on top.")
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.65))
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    // MARK: Pieces

    private func tabButton(_ t: Tab, _ title: String) -> some View {
        Button {
            withAnimation(.easeInOut(duration: 0.18)) { tab = t }
        } label: {
            Text(title)
                .font(.system(size: 11, weight: .bold))
                .tracking(1)
                .foregroundStyle(tab == t ? .black : .white.opacity(0.75))
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(tab == t ? Color.white : Color.white.opacity(0.12), in: Capsule())
        }
    }

    private func modeToggle(isManual: Bool, action: @escaping (Bool) -> Void) -> some View {
        HStack(spacing: 4) {
            modeButton("AUTO", selected: !isManual) { action(false) }
            modeButton("MANUAL", selected: isManual) { action(true) }
        }
    }

    private func modeButton(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 10, weight: .bold))
                .tracking(0.8)
                .foregroundStyle(selected ? .black : .white.opacity(0.7))
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(selected ? Color.white : Color.white.opacity(0.10), in: Capsule())
        }
    }

    private func labelledSlider(label: String, valueText: String,
                                binding: Binding<Double>,
                                range: ClosedRange<Double>,
                                step: Double? = nil) -> some View {
        HStack(spacing: 10) {
            Text(label)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white.opacity(0.75))
                .frame(width: 52, alignment: .leading)
            Group {
                if let step {
                    Slider(value: binding, in: range, step: step)
                } else {
                    Slider(value: binding, in: range)
                }
            }
            .tint(.white)
            Text(valueText)
                .font(.system(size: 12, weight: .semibold).monospacedDigit())
                .foregroundStyle(.white)
                .frame(width: 52, alignment: .trailing)
        }
    }

    private func shutterText(_ seconds: Double) -> String {
        if seconds >= 1 { return String(format: "%.1f\"", seconds) }
        let denominator = (1.0 / seconds).rounded()
        return "1/\(Int(denominator))"
    }

    private func lensText(_ position: Float) -> String {
        if position <= 0.02 { return "Closest" }
        if position >= 0.98 { return "Infinity" }
        return "\(Int((position * 100).rounded()))%"
    }
}
