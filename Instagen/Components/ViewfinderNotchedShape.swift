import SwiftUI

/// Rounded rectangle with optional smooth notch bumps protruding
/// INTO the shape interior: one on the bottom edge (the zoom
/// ruler's seat) and one on the left edge at vertical centre
/// (the side controls' option gauge, Jared 2026-12-19). When
/// used as a cutout mask, a notch area becomes opaque matte
/// material protruding into the viewfinder.
struct ViewfinderNotchedShape: Shape, InsettableShape, Animatable {
    var cornerRadius: CGFloat
    var bottomCornerRadius: CGFloat
    var notchDepth: CGFloat
    var notchWidthFraction: CGFloat
    var notchCornerRadius: CGFloat
    var outerHalfWidth: CGFloat
    var innerHalfWidth: CGFloat
    var leftNotchDepth: CGFloat
    var leftOuterHalfHeight: CGFloat
    var leftInnerHalfHeight: CGFloat
    private var insetAmount: CGFloat = 0

    init(
        cornerRadius: CGFloat = 36,
        bottomCornerRadius: CGFloat = 36,
        notchDepth: CGFloat = 0,
        notchWidthFraction: CGFloat = 0.65,
        notchCornerRadius: CGFloat = 32,
        outerHalfWidth: CGFloat = 155,
        innerHalfWidth: CGFloat = 90,
        leftNotchDepth: CGFloat = 0,
        leftOuterHalfHeight: CGFloat = 20,
        leftInnerHalfHeight: CGFloat = 5
    ) {
        self.cornerRadius = cornerRadius
        self.bottomCornerRadius = bottomCornerRadius
        self.notchDepth = notchDepth
        self.notchWidthFraction = notchWidthFraction
        self.notchCornerRadius = notchCornerRadius
        self.outerHalfWidth = outerHalfWidth
        self.innerHalfWidth = innerHalfWidth
        self.leftNotchDepth = leftNotchDepth
        self.leftOuterHalfHeight = leftOuterHalfHeight
        self.leftInnerHalfHeight = leftInnerHalfHeight
    }

    var animatableData: AnimatablePair<AnimatablePair<CGFloat, AnimatablePair<CGFloat, CGFloat>>, AnimatablePair<CGFloat, AnimatablePair<CGFloat, CGFloat>>> {
        get {
            AnimatablePair(
                AnimatablePair(notchDepth, AnimatablePair(outerHalfWidth, innerHalfWidth)),
                AnimatablePair(leftNotchDepth, AnimatablePair(leftOuterHalfHeight, leftInnerHalfHeight))
            )
        }
        set {
            notchDepth = newValue.first.first
            outerHalfWidth = newValue.first.second.first
            innerHalfWidth = newValue.first.second.second
            leftNotchDepth = newValue.second.first
            leftOuterHalfHeight = newValue.second.second.first
            leftInnerHalfHeight = newValue.second.second.second
        }
    }

    func inset(by amount: CGFloat) -> ViewfinderNotchedShape {
        var copy = self
        copy.insetAmount += amount
        return copy
    }

    func path(in rect: CGRect) -> Path {
        let inset = insetAmount
        let minX = rect.minX + inset
        let minY = rect.minY + inset
        let maxX = rect.maxX - inset
        let maxY = rect.maxY - inset
        let depth = max(0, notchDepth)
        let leftDepth = max(0, leftNotchDepth)

        let topR = max(0, cornerRadius - inset)
        let botR = max(0, bottomCornerRadius - inset)

        let centerX = (minX + maxX) / 2

        // Distance from center to each outside corner (where S-curve meets viewfinder edge)
        let effectiveOuter = outerHalfWidth - inset
        let notchLeftX = centerX - effectiveOuter
        let notchRightX = centerX + effectiveOuter

        // Distance from center to each inside corner (where S-curve meets ceiling)
        let effectiveInner = innerHalfWidth - inset
        let ceilingLeftX = centerX - effectiveInner
        let ceilingRightX = centerX + effectiveInner

        // S-curve spans the horizontal gap between outer and inner corners
        let curveW = effectiveOuter - effectiveInner

        // Kappa-like factor for smooth cubic bezier S-curve (horizontal tangents at both ends)
        let k: CGFloat = 0.55

        return Path { p in
            // Start at top-left after corner
            p.move(to: CGPoint(x: minX + topR, y: minY))

            // Top edge
            p.addLine(to: CGPoint(x: maxX - topR, y: minY))

            // Top-right corner
            p.addArc(
                center: CGPoint(x: maxX - topR, y: minY + topR),
                radius: topR, startAngle: .degrees(-90), endAngle: .degrees(0), clockwise: false
            )

            // Right edge down to bottom-right corner
            p.addLine(to: CGPoint(x: maxX, y: maxY - botR))

            // Bottom-right corner
            p.addArc(
                center: CGPoint(x: maxX - botR, y: maxY - botR),
                radius: botR, startAngle: .degrees(0), endAngle: .degrees(90), clockwise: false
            )

            if depth > 0.01 {
                // Bottom edge going LEFT to notch entry (right side)
                p.addLine(to: CGPoint(x: notchRightX, y: maxY))

                // Right S-curve: smooth sine from flat edge UP to ceiling
                // Horizontal tangent at start (flat edge) and at end (ceiling)
                p.addCurve(
                    to: CGPoint(x: ceilingRightX, y: maxY - depth),
                    control1: CGPoint(x: notchRightX - curveW * k, y: maxY),
                    control2: CGPoint(x: ceilingRightX + curveW * k, y: maxY - depth)
                )

                // Notch ceiling (flat top of bump, going left)
                p.addLine(to: CGPoint(x: ceilingLeftX, y: maxY - depth))

                // Left S-curve: smooth sine from ceiling back DOWN to flat edge
                // Horizontal tangent at start (ceiling) and at end (flat edge)
                p.addCurve(
                    to: CGPoint(x: notchLeftX, y: maxY),
                    control1: CGPoint(x: ceilingLeftX - curveW * k, y: maxY - depth),
                    control2: CGPoint(x: notchLeftX + curveW * k, y: maxY)
                )
            }

            // Bottom edge leftward to bottom-left corner
            p.addLine(to: CGPoint(x: minX + botR, y: maxY))

            // Bottom-left corner
            p.addArc(
                center: CGPoint(x: minX + botR, y: maxY - botR),
                radius: botR, startAngle: .degrees(90), endAngle: .degrees(180), clockwise: false
            )

            if leftDepth > 0.01 {
                // The left-edge notch: the same S-curve bump
                // rotated 90 degrees, centred vertically,
                // protruding RIGHT into the interior. Drawn
                // while travelling UP the left edge.
                let centerY = (minY + maxY) / 2
                let effectiveLeftOuter = leftOuterHalfHeight - inset
                let effectiveLeftInner = leftInnerHalfHeight - inset
                let notchBottomY = centerY + effectiveLeftOuter
                let notchTopY = centerY - effectiveLeftOuter
                let ceilingBottomY = centerY + effectiveLeftInner
                let ceilingTopY = centerY - effectiveLeftInner
                let curveH = effectiveLeftOuter - effectiveLeftInner
                let ceilingX = minX + leftDepth

                // Left edge up to the notch entry (bottom side)
                p.addLine(to: CGPoint(x: minX, y: notchBottomY))

                // Lower S-curve: from the edge UP to the ceiling
                // (vertical tangents at both ends)
                p.addCurve(
                    to: CGPoint(x: ceilingX, y: ceilingBottomY),
                    control1: CGPoint(x: minX, y: notchBottomY - curveH * k),
                    control2: CGPoint(x: ceilingX, y: ceilingBottomY + curveH * k)
                )

                // The notch's inner edge (ceiling), going up
                p.addLine(to: CGPoint(x: ceilingX, y: ceilingTopY))

                // Upper S-curve: from the ceiling back DOWN-out
                // to the edge
                p.addCurve(
                    to: CGPoint(x: minX, y: notchTopY),
                    control1: CGPoint(x: ceilingX, y: ceilingTopY - curveH * k),
                    control2: CGPoint(x: minX, y: notchTopY + curveH * k)
                )
            }

            // Left edge up
            p.addLine(to: CGPoint(x: minX, y: minY + topR))

            // Top-left corner
            p.addArc(
                center: CGPoint(x: minX + topR, y: minY + topR),
                radius: topR, startAngle: .degrees(180), endAngle: .degrees(270), clockwise: false
            )

            p.closeSubpath()
        }
    }
}
