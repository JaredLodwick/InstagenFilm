//
//  FilmStockMenuOverlay.swift
//  Instagen
//
//  Two-column grid browser for the film stocks, ported from the
//  original Instagen Mobile `StyleMenuOverlay`
//  (Instagen/StylePickerMenu.swift in
//  github.com/JaredLodwick/Instagen) on Dec 16, 2026.
//
//  Kept from the original: the glass panel that grows out of a
//  shutter-sized circle via a container-wide mask, the content
//  fade timing, the two-column grid (8pt spacing, ~171:174 tiles,
//  24pt tile corners), the selected tile's white wash + liquid
//  metal stroke, scroll-to-selected on open, and the parent
//  driven isOpen/onClosed mount-unmount handshake.
//
//  Dropped (AI-styles machinery with no film counterpart): the
//  custom-prompt input bar (and with it the bottom-anchored
//  flipped ScrollView, the keyboard tracking and the auth modal),
//  edit mode (hide/reorder + StylePreferencesManager), CDN
//  thumbnails and server tag badges.
//
//  Tiles are labels-only for now: each tile renders its stock's
//  name over a soft gradient placeholder. The thumbnail slot is
//  `thumbnailLayer(for:)` - the day a stock gets an image asset
//  named after its `FilmStockID.rawValue` in the asset catalog,
//  the tile picks it up with no layout change (the label moves
//  to a bottom band over the image). See PICKER-UI-NOTES.md.
//

import SwiftUI
import UIKit

// Two-column film stock picker overlay used by the camera screen
// when expanded from the footer carousel.
struct FilmStockMenuOverlay: View {
    let stocks: [FilmStockID]
    @Binding var selected: FilmStockID

    var onSelect: (FilmStockID) -> Void
    var onClose: () -> Void

    // Parent-driven open/close binding so we can animate shrink on close while staying mounted.
    @Binding var isOpen: Bool
    // Notify parent when our close animation completes so it can unmount us without any removal transition.
    var onClosed: (() -> Void)? = nil

    // Layout constants (content)
    private let interiorPadding: CGFloat = 8
    private let horizontalItemSpacing: CGFloat = 8
    private let verticalItemSpacing: CGFloat = 8
    private let tileCornerRadius: CGFloat = 24

    // Tile aspect ratio (~171:174, slightly taller than square)
    private let tileAspectRatio: CGFloat = 174.0 / 171.0

    // Final panel geometry
    // Note: finalSidePaddingBottomMode and finalBottomInset are configured by the parent (CameraScreen)
    var finalSidePaddingBottomMode: CGFloat = 8        // 8pt from screen edge (left/right)
    var finalBottomInset: CGFloat = 24                  // inset from bottom when bottom-anchored

    private let finalTopInset: CGFloat = 61             // minimum top inset (anchor top at y = 61)
    private let finalCornerRadius: CGFloat = 36

    // Start geometry (collapsed circle)
    var startCircleSize: CGFloat = 66
    private var startCornerRadius: CGFloat { startCircleSize / 2 }

    // Animation timing (shared spring)
    private let openAnimation: Animation = AnimationTokens.cameraChromeSpring
    private let closeDuration: TimeInterval = 0.42

    // Local animation progress 0 -> 1 (panel reveal)
    @State private var progress: CGFloat = 0

    // Content fade-in tied to open progress
    @State private var contentOpacity: CGFloat = 0

    // Small delay after the panel begins to open before content fades in
    private let contentFadeDelay: TimeInterval = 0.10

    private func label(for stock: FilmStockID) -> String {
        stock.displayName
    }

    @ViewBuilder
    private func placeholderTileBackground() -> some View {
        LinearGradient(
            colors: [Color.white.opacity(0.16), Color.white.opacity(0.06)],
            startPoint: .topLeading, endPoint: .bottomTrailing
        )
    }

    /// The tile's image layer. Today every stock falls through to
    /// the gradient placeholder; an image asset named after the
    /// stock's rawValue (e.g. "glacier200D") in the asset catalog
    /// becomes its thumbnail automatically.
    @ViewBuilder
    private func thumbnailLayer(for stock: FilmStockID) -> some View {
        if let image = UIImage(named: stock.rawValue) {
            Image(uiImage: image)
                .resizable()
                .scaledToFill()
        } else {
            placeholderTileBackground()
        }
    }

    private var hasThumbnail: (FilmStockID) -> Bool {
        { UIImage(named: $0.rawValue) != nil }
    }

    // Grid metrics for final scroll grid: two columns, fixed tile height, computed width.
    private func gridMetrics(finalWidth: CGFloat) -> (CGFloat) {
        let columns = 2
        let availableWidth = max(0, finalWidth - 2 * interiorPadding)
        let tileWidth = (availableWidth - horizontalItemSpacing) / CGFloat(columns)
        return (tileWidth)
    }

    // Shared tile content
    @ViewBuilder
    private func tileContent(stock: FilmStockID, width: CGFloat, height: CGFloat) -> some View {
        let isSelected = (stock == selected)
        let title = label(for: stock)
        let thumbnailed = hasThumbnail(stock)

        ZStack {
            thumbnailLayer(for: stock)

            // Stock name. With no thumbnail it is the tile's whole
            // content, centered; once a thumbnail exists it drops
            // to a legible band at the bottom of the image.
            if thumbnailed {
                VStack {
                    Spacer()
                    Text(title)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .frame(maxWidth: .infinity)
                        .background(
                            LinearGradient(
                                colors: [Color.black.opacity(0), Color.black.opacity(0.45)],
                                startPoint: .top, endPoint: .bottom
                            )
                        )
                }
            } else {
                Text(title)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .padding(.horizontal, 12)
            }

            if isSelected {
                Color.white.opacity(0.20)

                LiquidMetalRectStroke(
                    width: width,
                    height: height,
                    cornerRadius: tileCornerRadius,
                    parameters: PresetStyle.medium.makeParameters()
                )
            }
        }
        .frame(width: width, height: height)
        .clipShape(RoundedRectangle(cornerRadius: tileCornerRadius, style: .continuous))
        .shadow(color: Color.black.opacity(0.18), radius: 6, x: 0, y: 2)
        .contentShape(Rectangle())
        .accessibilityLabel(title)
        .accessibilityAddTraits(.isButton)
    }

    // Steady-state scrollable grid
    @ViewBuilder
    private func scrollGrid(finalWidth: CGFloat, finalHeight: CGFloat) -> some View {
        let columns = [
            GridItem(.flexible(), spacing: horizontalItemSpacing, alignment: .top),
            GridItem(.flexible(), spacing: horizontalItemSpacing, alignment: .top)
        ]
        let (tileWidth) = gridMetrics(finalWidth: finalWidth)
        let tileHeight = tileWidth * tileAspectRatio

        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: false) {
                LazyVGrid(columns: columns, alignment: .center, spacing: verticalItemSpacing) {
                    ForEach(stocks) { stock in
                        tileContent(stock: stock, width: tileWidth, height: tileHeight)
                            .id(stock)
                            .onTapGesture {
                                AppLogger.shared.log(.info, "Film", "Stock selected in grid: \(stock.displayName)")
                                let generator = UIImpactFeedbackGenerator(style: .medium)
                                generator.prepare()
                                generator.impactOccurred()
                                selected = stock
                                onSelect(stock)
                                onClose()
                            }
                    }
                }
                .padding(.horizontal, interiorPadding)
                .padding(.vertical, interiorPadding)
            }
            .clipped()
            .frame(width: finalWidth, height: finalHeight, alignment: .bottom)
            .onAppear {
                // Scroll to selected stock when menu first appears
                if stocks.contains(selected) {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                        withAnimation(.easeOut(duration: 0.3)) {
                            proxy.scrollTo(selected, anchor: .center)
                        }
                    }
                }
            }
            .onChangeCompat(of: isOpen) { open in
                // Scroll to selected stock when menu opens
                if open && stocks.contains(selected) {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                        withAnimation(.easeOut(duration: 0.3)) {
                            proxy.scrollTo(selected, anchor: .center)
                        }
                    }
                }
            }
        }
    }

    var body: some View {
        GeometryReader { geo in
            let topSafe: CGFloat = geo.safeAreaInsets.top
            let topInset: CGFloat = max(topSafe, finalTopInset)

            let finalWidth = max(0, geo.size.width - 2 * finalSidePaddingBottomMode)
            let finalHeight: CGFloat = max(0, geo.size.height - finalBottomInset - topInset)

            let maskWidth = startCircleSize + (finalWidth - startCircleSize) * progress
            let maskHeight = startCircleSize + (finalHeight - startCircleSize) * progress
            let maskCorner = startCornerRadius + (finalCornerRadius - startCornerRadius) * progress

            ZStack(alignment: .bottom) {
                // Glass background (non-interactive)
                let glassShape = RoundedRectangle(cornerRadius: finalCornerRadius, style: .continuous)
                Group {
                    GlassContainer(in: glassShape) {
                        Color.clear
                    }
                }
                .frame(width: finalWidth, height: finalHeight,
                       alignment: .bottom)
                .padding(.horizontal, finalSidePaddingBottomMode)
                .padding(.top, topInset)
                .padding(.bottom, finalBottomInset)
                .frame(maxWidth: .infinity, maxHeight: .infinity,
                       alignment: .bottom)
                .allowsHitTesting(false)
                .zIndex(1)

                // Content: scroll grid fades in as panel opens
                scrollGrid(finalWidth: finalWidth, finalHeight: finalHeight)
                    .opacity(contentOpacity)
                    .animation(openAnimation, value: contentOpacity)
                    .frame(width: finalWidth, height: finalHeight,
                           alignment: .bottom)
                    .padding(.horizontal, finalSidePaddingBottomMode)
                    .padding(.top, topInset)
                    .padding(.bottom, finalBottomInset)
                    .frame(maxWidth: .infinity, maxHeight: .infinity,
                           alignment: .bottom)
                    .zIndex(2)
            }
            .compositingGroup()
            // Container-wide mask to preserve the shutter-aligned grow/shrink
            .mask(
                RoundedRectangle(cornerRadius: maskCorner, style: .continuous)
                    .frame(width: maskWidth, height: maskHeight)
                    .padding(.horizontal, finalSidePaddingBottomMode)
                    .padding(.top, topInset)
                    .padding(.bottom, finalBottomInset)
                    .frame(maxWidth: .infinity, maxHeight: .infinity,
                           alignment: .bottom)
                    .animation(openAnimation, value: progress)
            )
            .animation(openAnimation, value: progress)
            .onAppear {
                AppLogger.shared.log(.info, "Film", "Opened film stock menu")

                // Reset animation states
                progress = 0
                contentOpacity = 0

                // Animate panel open
                withAnimation(openAnimation) {
                    progress = 1
                }
                // Fade in content shortly after open begins
                DispatchQueue.main.asyncAfter(deadline: .now() + contentFadeDelay) {
                    withAnimation(openAnimation) {
                        contentOpacity = 1
                    }
                }
            }
            .onChangeCompat(of: isOpen) { open in
                if open {
                    withAnimation(openAnimation) {
                        progress = 1
                        contentOpacity = 1
                    }
                } else {
                    AppLogger.shared.log(.info, "Film", "Closing film stock menu")
                    // Fade out content, then shrink panel
                    withAnimation(openAnimation) {
                        contentOpacity = 0
                    }
                    DispatchQueue.main.asyncAfter(deadline: .now() + closeDuration * 0.25) {
                        withAnimation(openAnimation) {
                            progress = 0
                        }
                    }
                    DispatchQueue.main.asyncAfter(deadline: .now() + closeDuration) {
                        onClosed?()
                    }
                }
            }
        }
        .zIndex(1000) // ensure above preview/footer
        .transition(.identity)
    }
}
