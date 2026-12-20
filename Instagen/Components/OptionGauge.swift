//
//  OptionGauge.swift
//  InstagenFilm
//
//  The side-control option gauge (Jared, 2026-12-19): when a
//  viewfinder control button is press-dragged, this shape
//  grows in along the viewfinder's bottom edge - the zoom
//  slider's seat and spring - with the control's options as
//  icons inside it instead of ruler ticks, and the current
//  selection's name above it, the way the zoom slider shows
//  its value. Modelled on the iPhone's Camera Control strips:
//  the thumb stays down and scrubs, the highlight follows.
//  Display only - the owning button's drag drives the
//  selection; this view just renders it.
//

import SwiftUI

struct OptionGaugeItem {
    let label: String
    let icon: AnyView

    init<Icon: View>(label: String, @ViewBuilder icon: () -> Icon) {
        self.label = label
        self.icon = AnyView(icon())
    }
}

struct OptionGauge: View {
    let items: [OptionGaugeItem]
    /// Index into items, or -1 when nothing is selected.
    let selection: Int
    /// The current selection's name, shown above the shape.
    let label: String

    // Grow-in, mirroring the zoom slider's appear spring.
    @State private var appearProgress: CGFloat = 0

    private let gaugeHeight: CGFloat = 56
    // Same share of the width the zoom ruler occupies.
    private let widthFraction: CGFloat = 0.54

    var body: some View {
        GeometryReader { geo in
            let visibleWidth = geo.size.width * widthFraction
            ZStack {
                Text(label)
                    .font(.system(size: 16, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.45), radius: 3, x: 0, y: 1)
                    .opacity(Double(appearProgress))
                    .offset(y: -gaugeHeight / 2 - 14)

                ZStack {
                    Capsule()
                        .fill(Color.black.opacity(0.55))
                    Capsule()
                        .stroke(Color.white.opacity(0.14), lineWidth: 0.6)
                    HStack(spacing: 0) {
                        ForEach(items.indices, id: \.self) { index in
                            ZStack {
                                if index == selection {
                                    Circle()
                                        .fill(Color.white)
                                        .frame(width: 40, height: 40)
                                        .transition(.scale.combined(with: .opacity))
                                }
                                items[index].icon
                                    .foregroundStyle(index == selection ? Color.black : Color.white.opacity(0.85))
                            }
                            .frame(maxWidth: .infinity)
                            .animation(.spring(response: 0.25, dampingFraction: 0.8), value: selection)
                        }
                    }
                    .padding(.horizontal, 10)
                }
                .frame(width: visibleWidth, height: gaugeHeight)
                .scaleEffect(x: 0.7 + 0.3 * appearProgress,
                             y: max(appearProgress, 0.01))
                .opacity(Double(appearProgress))
            }
            .frame(width: geo.size.width, height: gaugeHeight)
        }
        .frame(height: gaugeHeight)
        .onAppear {
            withAnimation(.spring(response: 0.3, dampingFraction: 0.75)) {
                appearProgress = 1
            }
        }
    }
}
