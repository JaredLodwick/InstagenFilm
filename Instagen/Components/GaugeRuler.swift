//
//  GaugeRuler.swift
//  InstagenFilm
//
//  The zoom slider's ruler, reborn vertical (Jared,
//  2026-12-19): the same notched scale - 2.5pt bars on a
//  5pt pitch, longer majors, the centre notch popped bright
//  with a decay trail as it is crossed, edge fades, and the
//  fixed orange indicator at centre - rotated 90 degrees to
//  live in the viewfinder frame's left-edge notch as the
//  manual slider for the exposure, focus and white-balance
//  gauges. Value increases upward. Display only: the owning
//  control's drags drive the value.
//

import SwiftUI

struct GaugeRuler: View {
    /// The value at the centre indicator.
    var value: Double
    var range: ClosedRange<Double>
    /// Value units per notch.
    var perNotch: Double
    /// Every Nth notch from the range minimum is a major.
    var majorEvery: Int
    /// Auto mode: the ruler rests dimmed at the last value.
    var dimmed: Bool = false
    /// Draw the Auto detent (an "A") in the stream, this
    /// many detents below the range minimum - it is part
    /// of the same canvas as the notches, so the two can
    /// never drift onto different planes. Nil hides it.
    var autoDetentGap: Double? = nil
    /// Whether Auto is the control's current mode (the A
    /// draws in the picker's amber).
    var isAuto: Bool = false

    // The zoom ruler's geometry and greys, carried over.
    private let notchThickness: CGFloat = 2.5
    private let pitch: CGFloat = 5
    private let normalLength: CGFloat = 11
    private let majorLength: CGFloat = 16
    private let indicatorLength: CGFloat = 22
    private let fadeWidth: CGFloat = 24

    private let normalWhite: CGFloat = 0.294       // #4B4B4B
    private let accentWhite: CGFloat = 185.0 / 255 // #B9B9B9
    private let popWhite: CGFloat = 250.0 / 255    // #FAFAFA

    // Notch pop: when each notch index last crossed centre.
    @State private var notchPopTimes: [Int: CFTimeInterval] = [:]
    @State private var lastCenterNotch: Int = -1
    private let popDuration: CFTimeInterval = 0.25

    private var totalNotches: Int {
        Int(((range.upperBound - range.lowerBound) / perNotch).rounded())
    }

    var body: some View {
        TimelineView(.animation) { _ in
            let drawTime = CACurrentMediaTime()
            Canvas { context, size in
                let centerY = size.height / 2
                let halfHeight = size.height / 2
                let currentIndex = (value - range.lowerBound) / perNotch
                let centerIdx = Int(currentIndex.rounded())
                let halfVisible = Int(ceil(size.height / pitch / 2)) + 2
                let firstIndex = max(0, Int(floor(currentIndex)) - halfVisible)
                let lastIndex = min(totalNotches, Int(ceil(currentIndex)) + halfVisible)
                guard firstIndex <= lastIndex else { return }

                for i in firstIndex...lastIndex {
                    let offsetFromCenter = (CGFloat(i) - CGFloat(currentIndex)) * pitch
                    let y = centerY - offsetFromCenter

                    // Edge fade
                    let distFromEdge = halfHeight - abs(offsetFromCenter)
                    if distFromEdge <= 0 { continue }
                    var alpha: CGFloat = distFromEdge < fadeWidth ? distFromEdge / fadeWidth : 1.0
                    if dimmed { alpha *= 0.35 }

                    let isMajor = majorEvery > 0 && i % majorEvery == 0
                    let baseLength: CGFloat = isMajor ? majorLength : normalLength
                    let baseWhite: CGFloat = isMajor ? accentWhite : normalWhite

                    let length: CGFloat
                    let white: CGFloat
                    if i == centerIdx {
                        length = indicatorLength
                        white = popWhite
                    } else if let popTime = notchPopTimes[i] {
                        let t = min(1, CGFloat((drawTime - popTime) / popDuration))
                        length = indicatorLength + (baseLength - indicatorLength) * t
                        white = popWhite + (baseWhite - popWhite) * t
                    } else {
                        length = baseLength
                        white = baseWhite
                    }

                    let rect = CGRect(x: size.width / 2 - length / 2, y: y - notchThickness / 2,
                                      width: length, height: notchThickness)
                    let path = Path(roundedRect: rect, cornerRadius: notchThickness / 2)
                    context.fill(path, with: .color(Color(white: white).opacity(alpha)))
                }

                // The Auto detent: an A in the stream at
                // its detent position below the minimum,
                // edge-faded like a notch and riding the
                // same value - one plane with the notches.
                if let gap = autoDetentGap {
                    let aOffset = (currentIndex + gap) * pitch
                    let aY = centerY + aOffset
                    let aDistFromEdge = halfHeight - abs(aOffset)
                    if aDistFromEdge > -20 {
                        var aAlpha: CGFloat = aDistFromEdge < fadeWidth ? max(0, aDistFromEdge / fadeWidth) : 1.0
                        if dimmed { aAlpha *= 0.35 }
                        let aText = Text("A")
                            .font(.system(size: 17, weight: .bold, design: .rounded))
                            .foregroundColor((isAuto ? Color.orange : Color.white.opacity(0.85)).opacity(aAlpha))
                        context.draw(aText, at: CGPoint(x: size.width / 2, y: aY))
                    }
                }

                // The fixed orange indicator at centre - the
                // zoom ruler's marker, rotated.
                let indicator = CGRect(x: size.width / 2 - indicatorLength / 2, y: centerY - notchThickness / 2,
                                       width: indicatorLength, height: notchThickness)
                context.fill(Path(roundedRect: indicator, cornerRadius: notchThickness / 2),
                             with: .color(Color.orange.opacity(dimmed ? 0.35 : 1)))
            }
        }
        .onChange(of: value) { _, newValue in
            let centerIdx = Int(((newValue - range.lowerBound) / perNotch).rounded())
            guard centerIdx != lastCenterNotch else { return }
            // Fast flicks skip the pop trail entirely -
            // recording every crossed notch on a long
            // throw spams state writes within a frame.
            if abs(centerIdx - lastCenterNotch) > 8 {
                lastCenterNotch = centerIdx
                return
            }
            if lastCenterNotch >= 0 {
                var pops = notchPopTimes
                let now = CACurrentMediaTime()
                let lo = min(lastCenterNotch, centerIdx)
                let hi = max(lastCenterNotch, centerIdx)
                for idx in lo..<hi { pops[idx] = now }
                let cutoff = now - popDuration - 0.1
                notchPopTimes = pops.filter { $0.value > cutoff }
            }
            lastCenterNotch = centerIdx
        }
        .onAppear {
            lastCenterNotch = Int(((value - range.lowerBound) / perNotch).rounded())
        }
    }
}
