//
//  CaptureGridView.swift
//  InstagenFilm
//
//  The capture grid over the viewfinder (Jared, field test
//  2026-12-19): rule-of-thirds or the golden-ratio (phi)
//  grid, cycled by the grid button in the viewfinder's
//  control row. Drawn inside the viewfinder rect only.
//

import SwiftUI

struct CaptureGridView: View {
    /// 1 = rule of thirds, 2 = golden ratio.
    var mode: Int

    var body: some View {
        GeometryReader { geo in
            Path { path in
                let w = geo.size.width
                let h = geo.size.height
                // Golden ratio divisions (1/phi^2 and 1/phi),
                // or the even thirds.
                let fractions: [CGFloat] = mode == 2
                    ? [0.382, 0.618]
                    : [1.0 / 3.0, 2.0 / 3.0]
                for f in fractions {
                    path.move(to: CGPoint(x: w * f, y: 0))
                    path.addLine(to: CGPoint(x: w * f, y: h))
                    path.move(to: CGPoint(x: 0, y: h * f))
                    path.addLine(to: CGPoint(x: w, y: h * f))
                }
            }
            .stroke(Color.white.opacity(0.45), lineWidth: 0.8)
        }
        .allowsHitTesting(false)
    }
}
