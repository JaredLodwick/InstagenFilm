//
//  HistogramView.swift
//  Instagen
//
//  The live histogram: the camera feed's RGB channels,
//  drawn additively so overlaps brighten toward white -
//  the classic camera histogram. A channel's end bin drawn
//  solid red means that channel is clipping at that end.
//

import SwiftUI

struct HistogramView: View {
    let red: [Float]
    let green: [Float]
    let blue: [Float]
    /// The plate's corner radius: 6 on the expanded
    /// plate; the collapsed toolbar button passes its
    /// full half-width, which rounds the plate into the
    /// circle the histogram fills.
    var cornerRadius: CGFloat = 6

    var body: some View {
        Canvas { context, size in
            drawChannel(context: context, size: size, bins: blue, color: .blue)
            drawChannel(context: context, size: size, bins: green, color: .green)
            drawChannel(context: context, size: size, bins: red, color: .red)
        }
        .background(Color.black.opacity(0.45))
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .stroke(Color.white.opacity(0.18), lineWidth: 0.6))
    }

    private func drawChannel(context: GraphicsContext, size: CGSize,
                             bins: [Float], color: Color) {
        guard !bins.isEmpty else { return }
        var context = context
        context.blendMode = .plusLighter
        let barWidth = size.width / CGFloat(bins.count)
        for (index, value) in bins.enumerated() {
            let height = CGFloat(value) * size.height
            guard height > 0.5 else { continue }
            let rect = CGRect(x: CGFloat(index) * barWidth,
                              y: size.height - height,
                              width: barWidth + 0.5,
                              height: height)
            let clipping = (index == 0 || index == bins.count - 1) && value > 0.85
            context.fill(Path(rect),
                         with: .color(clipping ? .red : color.opacity(0.5)))
        }
    }
}
