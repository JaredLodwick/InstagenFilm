//
//  MarqueeText.swift
//  Instagen
//
//  Scrolls text back and forth when it overflows its container.
//  Uses Canvas with explicit context.clip() for guaranteed pixel-level clipping.
//  Sizes itself to `min(textWidth, maxWidth)` so the parent can hug contents.
//

import SwiftUI
import UIKit

struct MarqueeText: View {
    let text: String
    let font: Font
    let color: Color
    var maxWidth: CGFloat
    var speed: Double = 30 // pts per second
    var pauseDuration: Double = 2 // seconds at each end

    // Synchronous text measurement via UIKit — deterministic, no layout needed
    private var textWidth: CGFloat {
        let uiFont = UIFont.systemFont(ofSize: 15, weight: .semibold)
        return ceil((text as NSString).size(withAttributes: [.font: uiFont]).width)
    }

    private var overflow: CGFloat { max(0, textWidth - max(maxWidth, 1)) }
    private var containerWidth: CGFloat { min(textWidth, max(maxWidth, 1)) }

    @State private var animationStart: Date = .now

    private let fadeWidth: CGFloat = 16

    var body: some View {
        Group {
            if overflow > 0 {
                // Scrolling: TimelineView drives frame-by-frame Canvas redraws
                TimelineView(.animation) { timeline in
                    let off = currentOffset(at: timeline.date)
                    marqueeCanvas(offset: off)
                        .mask(fadeMask(offset: off))
                }
            } else {
                // Static: text fits, no animation needed
                marqueeCanvas(offset: 0)
            }
        }
        .frame(width: containerWidth, height: 20)
    }

    /// Gradient mask: right edge always fades; left edge fades only while scrolling.
    private func fadeMask(offset: CGFloat) -> some View {
        let leftOpacity = min(1, abs(offset) / fadeWidth) // 0 at rest -> 1 when scrolled >= fadeWidth

        return HStack(spacing: 0) {
            LinearGradient(colors: [.black.opacity(1 - leftOpacity), .black],
                           startPoint: .leading, endPoint: .trailing)
                .frame(width: fadeWidth)

            Color.black // fully opaque middle

            LinearGradient(colors: [.black, .clear],
                           startPoint: .leading, endPoint: .trailing)
                .frame(width: fadeWidth)
        }
    }

    private func marqueeCanvas(offset: CGFloat) -> some View {
        Canvas { context, size in
            // Explicit clip to canvas bounds — guarantees nothing draws outside
            context.clip(to: Path(CGRect(origin: .zero, size: size)))

            let resolved = context.resolve(
                Text(text).font(font).foregroundColor(color)
            )
            // anchor: .leading places the text's left edge at x = offset
            context.draw(resolved, at: CGPoint(x: offset, y: size.height / 2), anchor: .leading)
        }
    }

    private func currentOffset(at date: Date) -> CGFloat {
        guard overflow > 0 else { return 0 }

        let scrollDuration = overflow / speed
        let cycleDuration = pauseDuration + scrollDuration + pauseDuration + scrollDuration
        let elapsed = date.timeIntervalSince(animationStart)

        guard elapsed > 0 else { return 0 }

        let phase = elapsed.truncatingRemainder(dividingBy: cycleDuration)

        if phase < pauseDuration {
            // Pause at start
            return 0
        } else if phase < pauseDuration + scrollDuration {
            // Scrolling left: text slides so the end comes into view
            let t = (phase - pauseDuration) / scrollDuration
            return CGFloat(-overflow * t)
        } else if phase < pauseDuration + scrollDuration + pauseDuration {
            // Pause at end
            return -overflow
        } else {
            // Scrolling right: text slides back to start
            let t = (phase - pauseDuration - scrollDuration - pauseDuration) / scrollDuration
            return CGFloat(-overflow * (1 - t))
        }
    }
}
