//
//  FilmStockCarousel.swift
//  Instagen
//
//  Film stock picker for the camera footer: an infinite-scroll
//  carousel of stock labels behind a glass pill, bound straight
//  to `camera.loadedStockID`.
//
//  PROVENANCE (rewritten Dec 17, 2026): there are TWO different
//  original carousels. The one in the GitHub repo
//  (Components/StyleCarousel.swift) positions labels by COMPUTED
//  offsets from a measured-width table. The one in Jared's local
//  Instagen checkout - the build he actually runs - is
//  `PromptModuleCarouselView`, embedded in the local
//  CameraFooterView.swift: a real ScrollView whose selected item
//  is centered by `ScrollViewProxy.scrollTo(_:anchor: .center)`,
//  with item centers MEASURED via a preference key in a named
//  coordinate space (used only to find the nearest item, never
//  to position anything). The first fork port used the GitHub
//  design; on device the selected (orange) label sat up to half
//  a label-step off the pill's center, drifting left or right
//  depending on the stock - the width table is written by
//  several render passes at mixed font weights (the measurement
//  layer and the pill layer render semibold, the scrolling row
//  renders unselected labels medium), so the computed positions
//  never quite matched any rendered layer. This version is a
//  port of the LOCAL original: centering is structural (the
//  ScrollView owns it), so the highlighted label is in the
//  center of the pill by construction.
//
//  Auto-collapse timing also follows the local original:
//  restDebounceDelay (0.10) + extraDelayAfterTouchUp (0.25) -
//  the close is scheduled 0.35s after the carousel comes to
//  rest and is RESCHEDULED by every scroll/center update while
//  active, so it lands ~0.35s after the snap spring (0.29s)
//  settles: drag -> snap (label centered in pill) -> brief
//  dwell -> collapse to the compact capsule. (The GitHub
//  original and the first port used a flat 0.5s after drag
//  end.)
//
//  Adaptations from the local original:
//  - PromptModulesStore (module id strings) is replaced by
//    value inputs: the stock list and a `selection` binding the
//    footer wires to `camera.loadedStockID`, so captures, the
//    print preview and diagnostics follow the carousel.
//  - The original kept the committed module in its store and a
//    separate `liveDisplayModule` for the pill text. Here the
//    selection binding itself is written live as labels pass
//    the center (one write per stock step, guarded so
//    programmatic scrolls never write), which is what makes
//    the fork's print preview follow the swipe; the pill text
//    reads `liveCenterStock ?? selection`.
//  - The centered label is orange + semibold while the picker
//    is expanded (the fork's established look); at rest the
//    pill shows the loaded stock in white, as in the original.
//  - The pill reads CLOSE while the stock grid menu is open,
//    and a tap on the carousel closes the grid (the fork's
//    menu pattern; the original hid the carousel instead).
//  - The fork's outer dark track capsule with the liquid-metal
//    edge is kept; the labels scroll under the glass pill and
//    the centered one shows through it, as in the original.
//
//  Dec 21, 2026: the original's REST state restored
//  (Jared: "the style picker showed the next and
//  previous styles peeking out from the sides - we
//  lost that"). The fork's collapse had shrunk the
//  track onto the pill and hidden the label row, so
//  at rest only the lone pill showed. The original
//  (StyleCarousel) keeps the track wide at rest -
//  collapsedMaskWidth = max(innerPillWidth + 40,
//  containerWidth - 192) - and keeps the labels
//  visible inside it, with a pill-sized hole cut out
//  of the row's mask so the centred label never
//  doubles under the pill. Both halves are ported
//  here onto the fork's ScrollView construction;
//  while expanded, the centred label is carried by
//  the crisp top layer (the hole removes its
//  under-glass copy, which the layer replaces).
//
//  Dec 21, 2026, later: the layers split on release
//  (Jared's recording: "the top label layers animate
//  into the resting position but the bottom label
//  stack is not animating - they all should always
//  move at a one to one rate"). He was right: the
//  pill's own text, the crisp top layer and the
//  scrolling row were three renderings on three
//  clocks (a static centered label, a preference-
//  positioned copy, the ScrollView). The fix is
//  structural: ONE moving text layer. The row now
//  renders ABOVE the glass (the pill is glass only),
//  in uniform semibold; the neighbours' dimming is
//  a positional-free black shade with the pill cut
//  out of it, laid over the row; the pill's label
//  survives only as the width measurer and the
//  grid's CLOSE text. The pill-sized hole the
//  earlier Dec 21 build cut into the row's mask is
//  gone - with a single layer there is nothing to
//  double. `labelsVisible` remains as bookkeeping
//  state in the gesture handlers but no longer
//  gates any rendering.
//
//  Dec 17, 2026, second device pass - three fixes:
//  - Crisp top label layer: the first re-port kept only the
//    scrolling row UNDER the glass pill, so while dragging the
//    centered label was visible purely through the pill's
//    Liquid Glass and rendered smeared (Jared: "the top label
//    that is visible, supposed to be clear... part of it is
//    now gone. I can only see the list below"). The GitHub
//    original's pill has a THIRD layer for exactly this: a
//    crisp copy of the labels ON TOP of the glass, feathered
//    by a narrower blurred capsule mask. (The local original
//    gets away without it - its labels are glass buttons; the
//    fork's are plain text.) Restored here, positioned from
//    the MEASURED item centers instead of the GitHub version's
//    computed offsets, so the crisp copy registers exactly
//    with the under-glass row.
//  - Collapse desync: after a drag the track could stay
//    expanded with the labels visible while the footer's
//    buttons were already back - the carousel's internal
//    expanded state and the footer's `isPickerActive` had
//    drifted apart. Two fork-only divergences fed it: the
//    footer wrapped the carousel in `.equatable()` (neither
//    original does), which can swallow the carousel's
//    internal `onChange(of: isPickerActive)` - the handler
//    that drives the collapse - whenever `selection` does
//    not change in the same update (a drag that lands back
//    on the same stock changes nothing else); and the row's
//    centered label swapped font weight (medium/semibold),
//    changing its width, shifting every measured center and
//    churning the preference stream the snap/close
//    scheduling listens to. The `.equatable()` gate is gone
//    (the footer no longer applies it; this view no longer
//    declares Equatable) and the row's labels are a uniform
//    weight, highlighted by color only - the local
//    original's row is uniform-weight too.
//

import SwiftUI
import CoreHaptics
import UIKit

// Liquid metal parameters for the carousel track outline
private let filmCarouselStrokeParams = PresetStyle.light.makeParameters()

/// Measured item centers in the carousel's local coordinate
/// space (verbatim from the local original).
private struct FilmCarouselItemCenterKey: PreferenceKey {
    static var defaultValue: [String: CGFloat] = [:]
    static func reduce(value: inout [String: CGFloat], nextValue: () -> [String: CGFloat]) {
        value.merge(nextValue(), uniquingKeysWith: { $1 })
    }
}

// MARK: - FilmStockCarousel Component

struct FilmStockCarousel: View {
    let stocks: [FilmStockID]
    @Binding var selection: FilmStockID
    @Binding var isPickerActive: Bool

    var isMenuOpen: Bool = false
    var onOpenMenu: (() -> Void)? = nil
    var onCloseMenu: (() -> Void)? = nil

    // MARK: - Layout Constants (local original)

    private let capsuleHeight: CGFloat = 48
    private let itemSpacing: CGFloat = 32.5
    private let itemPaddingHorizontal: CGFloat = 12
    private let capsuleSidePadding: CGFloat = 24

    // MARK: - Timing (local original)

    private let snapDuration: Double = 0.29
    private let extraDelayAfterTouchUp: Double = 0.25
    private let restDebounceDelay: Double = 0.10

    // MARK: - State

    @State private var itemCenters: [String: CGFloat] = [:]
    @State private var labelsVisible: Bool = false
    /// Tap detection for the drag gesture below: a touch that
    /// never moves past the threshold is a tap. Tracked per
    /// touch because the container's own tap gesture is
    /// swallowed by the ScrollView (see dragGesture).
    @State private var touchTracked: Bool = false
    @State private var touchWasTap: Bool = false
    @State private var menuOpenAtTouchDown: Bool = false
    @State private var isProgrammaticSnap: Bool = false
    /// Scroll-derived selection writes (the live center write
    /// and the rest snap) stay closed until the appear
    /// positioning has completed. At cold start the scroll
    /// view sits at offset 0 - the first copy, Glacier's
    /// neighbourhood - and the centers reports that arrive
    /// before handleAppear's scroll to the restored stock
    /// lands used to write that first stock into the
    /// selection, stomping the persisted loaded stock on
    /// every launch (and persisting the stomp).
    @State private var didCompleteInitialPositioning: Bool = false
    @State private var liveCenterStock: FilmStockID?
    @State private var closeWorkItem: DispatchWorkItem?
    @State private var snapWorkItem: DispatchWorkItem?
    @State private var pillTextWidth: CGFloat = 0
    @State private var maskProgress: CGFloat = 0  // 0 = collapsed, 1 = expanded
    @State private var selectionFeedback = UISelectionFeedbackGenerator()

    // Infinite scroll: repeat stocks multiple times
    private let copies: Int = 5
    private var middleCopy: Int { copies / 2 }

    private struct RepeatedItem: Identifiable, Equatable {
        let id: String
        let base: FilmStockID
        let copyIndex: Int
    }

    private var repeatedItems: [RepeatedItem] {
        guard !stocks.isEmpty else { return [] }
        var result: [RepeatedItem] = []
        for copy in 0..<copies {
            for base in stocks {
                result.append(RepeatedItem(
                    id: "\(base.rawValue)#\(copy)",
                    base: base,
                    copyIndex: copy
                ))
            }
        }
        return result
    }

    private func idForMiddleCopy(_ stock: FilmStockID) -> String {
        "\(stock.rawValue)#\(middleCopy)"
    }

    /// The stock the pill names: the live centered stock while
    /// scrolling, otherwise the loaded stock.
    private var displayStock: FilmStockID {
        liveCenterStock ?? selection
    }

    private var currentLabelText: String {
        if isMenuOpen { return "CLOSE" }
        return displayStock.displayName.uppercased()
    }

    /// The pill's full width: the measured label width plus
    /// the side padding. Drives the collapsed mask width and
    /// the crisp top layer's feathered mask.
    private var innerPillWidth: CGFloat {
        max(pillTextWidth + (2 * capsuleSidePadding), 80)
    }

    // MARK: - Body

    var body: some View {
        GeometryReader { outerGeo in
            let localCenterX = outerGeo.size.width / 2.0
            let expandedMaskWidth = outerGeo.size.width
            // The original's collapsed width (StyleCarousel):
            // the pill plus a margin, or the footer width
            // minus 192 (24 edge + 56 button + 16 gap on
            // each side), whichever is wider - so at rest
            // the track stays wide and the neighbouring
            // stocks show inside it. The fork's first port
            // collapsed the track onto the pill itself,
            // which is what hid the neighbours (Jared,
            // 2026-12-21). While the stock grid is open the
            // track still collapses onto the CLOSE pill.
            let measuredCollapsed = isMenuOpen ? innerPillWidth
                : max(innerPillWidth + 40, outerGeo.size.width - 192)
            let interpolatedMaskWidth = measuredCollapsed + (expandedMaskWidth - measuredCollapsed) * maskProgress

            ZStack {
                // Layer 0: outer dark track with liquid metal
                // edge (the fork's look), sized by the same
                // interpolated width as the label mask.
                Capsule()
                    .fill(Color.black.opacity(0.4))
                    .frame(width: interpolatedMaskWidth, height: capsuleHeight)
                    .overlay {
                        LiquidMetalRectStroke(
                            width: interpolatedMaskWidth,
                            height: capsuleHeight,
                            cornerRadius: capsuleHeight / 2,
                            parameters: filmCarouselStrokeParams
                        )
                    }

                // Layer 1: the glass pill, centered, UNDER
                // the label row. The row renders above the
                // glass, so the pill carries no text of its
                // own while picking (its label survives only
                // as the width measurer, and as the visible
                // CLOSE text while the stock grid is open).
                HStack {
                    Spacer()
                    pillView()
                    Spacer()
                }
                .allowsHitTesting(false)

                // Layer 2: the scrolling labels - the ONLY
                // moving text layer (Jared, 2026-12-21: every
                // label layer must move 1:1 with the others,
                // always). The ScrollView owns the geometry:
                // scrollTo(anchor: .center) puts the selected
                // label's center exactly on the container's
                // center, inside the pill window. There is no
                // second positional copy of the labels
                // anywhere: the pill's label and the old
                // crisp top layer were separate renderings
                // that animated on their own clocks during
                // the snap and visibly split from this row.
                ScrollViewReader { proxy in
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: itemSpacing) {
                            Color.clear.frame(width: outerGeo.size.width / 2)

                            ForEach(repeatedItems) { item in
                                let isCentered = item.base == displayStock

                                // Uniform font weight for every
                                // label: a weight swap on the
                                // centered label changes its
                                // width, shifts every measured
                                // center, and churns the
                                // preference stream the snap /
                                // close scheduling listens to.
                                // Semibold throughout, matching
                                // the pill labels of the original;
                                // the highlight is color only -
                                // orange for the centered stock
                                // while the picker is active,
                                // white otherwise. Neighbours
                                // read dimmer through the shade
                                // layer above, not their own
                                // color, so color never has to
                                // change with position.
                                Text(item.base.displayName.uppercased())
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundStyle(isCentered && isPickerActive ? Color.orange : Color.white)
                                    .fixedSize(horizontal: true, vertical: false)
                                    .id(item.id)
                                    .background(geometryPreference(itemID: item.id))
                                    // Visible at rest as well as
                                    // expanded (the original's
                                    // row only hides for the
                                    // stock grid): the centred
                                    // label sits in the pill
                                    // window above the glass, and
                                    // the neighbours peek out
                                    // from behind the pill's
                                    // edges inside the track.
                                    // Hidden until the initial
                                    // positioning lands, so a
                                    // cold start never flashes
                                    // the unscrolled first copy.
                                    .opacity(!isMenuOpen && didCompleteInitialPositioning ? 1 : 0)
                            }

                            Color.clear.frame(width: outerGeo.size.width / 2)
                        }
                        .padding(.horizontal, itemPaddingHorizontal)
                        .frame(height: capsuleHeight, alignment: .center)
                    }
                    .simultaneousGesture(dragGesture(localCenterX: localCenterX, proxy: proxy))
                    .onPreferenceChange(FilmCarouselItemCenterKey.self) { centers in
                        handleCentersChange(centers, localCenterX: localCenterX, proxy: proxy)
                    }
                    .onChangeCompat(of: selection) { newStock in
                        handleExternalSelection(newStock, proxy: proxy)
                    }
                    .onChangeCompat(of: isMenuOpen) { open in
                        if open {
                            // Grid is opening: settle back to the
                            // compact CLOSE pill.
                            cancelClose()
                            labelsVisible = false
                            isPickerActive = false
                            withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
                                maskProgress = 0
                            }
                        } else {
                            // Grid closed (a pick writes the
                            // selection first): land centered on
                            // the loaded stock, no expansion.
                            proxy.scrollTo(idForMiddleCopy(selection), anchor: .center)
                            liveCenterStock = nil
                        }
                    }
                    .onAppear {
                        handleAppear(proxy: proxy)
                    }
                }
                .mask(
                    // The track capsule with a horizontal
                    // edge fade: the row shows inside the
                    // track's current width and nowhere else.
                    Capsule()
                        .frame(width: interpolatedMaskWidth, height: capsuleHeight)
                        .mask(
                            LinearGradient(
                                stops: [
                                    .init(color: .clear, location: 0),
                                    .init(color: .white, location: 0.15),
                                    .init(color: .white, location: 0.85),
                                    .init(color: .clear, location: 1)
                                ],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                            .frame(width: interpolatedMaskWidth, height: capsuleHeight)
                        )
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                )
                                .frame(width: interpolatedMaskWidth, height: capsuleHeight)
                            )
                        Capsule()
                            .frame(width: innerPillWidth, height: capsuleHeight)
                            .blendMode(.destinationOut)
                    }
                    .compositingGroup()
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                )

                // Layer 3: the dimming shade - a plain
                // black capsule the size of the track with
                // the pill's shape cut out of it, laid over
                // the row. Labels outside the pill read
                // dimmed; the label in the pill window
                // stays at full strength. It carries no
                // position of its own and never moves, so
                // it cannot drift from the row (the 1:1
                // rule above).
                ZStack {
                    Capsule()
                        .fill(Color.black.opacity(0.4))
                        .frame(width: interpolatedMaskWidth, height: capsuleHeight)
                    Capsule()
                        .frame(width: innerPillWidth, height: capsuleHeight)
                        .blendMode(.destinationOut)
                }
                .compositingGroup()
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                .allowsHitTesting(false)
                .opacity(isMenuOpen ? 0 : 1)
            .coordinateSpace(name: "FilmCarouselLocal")
            .contentShape(Rectangle())
            // No .onTapGesture here: a tap on the container never
            // fired - the ScrollView and the minimum-distance-0
            // drag gesture below claim every touch first, so the
            // stock grid stopped opening on tap (Jared, Dec 17,
            // 2026). Taps are detected inside dragGesture itself,
            // the one gesture that provably receives them.
            .onLongPressGesture(minimumDuration: 0.3) {
                guard !isMenuOpen else { return }
                let generator = UIImpactFeedbackGenerator(style: .medium)
                generator.prepare()
                generator.impactOccurred()
                onOpenMenu?()
            }
        }
        .frame(height: capsuleHeight)
        .onChangeCompat(of: isPickerActive) { active in
            withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
                maskProgress = active ? 1 : 0
            }
            if !active {
                labelsVisible = false
                cancelClose()
                liveCenterStock = nil
            }
        }
        .animation(.easeInOut(duration: 0.2), value: labelsVisible)
    }

    // MARK: - Pill

    @ViewBuilder
    private func pillView() -> some View {
        if #available(iOS 18.0, *) {
            GlassContainer(in: Capsule(), level: .clear) {
                pillLabel()
            }
        } else {
            ZStack {
                Capsule().fill(.ultraThinMaterial)
                Capsule().stroke(Color.white.opacity(0.10), lineWidth: 0.6)
                pillLabel()
            }
            .frame(height: capsuleHeight)
        }
    }

    @ViewBuilder
    private func pillLabel() -> some View {
        Text(currentLabelText)
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(.white)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, capsuleSidePadding)
            .frame(height: capsuleHeight, alignment: .center)
            // Invisible while picking: the scrolling
            // row's centered label, above the glass, is
            // the pill's text now. This label still
            // measures the text width that sizes the
            // pill, and it is the visible text only in
            // the stock grid's CLOSE state.
            .opacity(isMenuOpen ? 1 : 0)
            .accessibilityHidden(!isMenuOpen)
            .accessibilityLabel(isMenuOpen ? "Close film stocks" : "Loaded film")
            .background(
                GeometryReader { geo in
                    Color.clear
                        .onAppear {
                            pillTextWidth = geo.size.width - (2 * capsuleSidePadding)
                        }
                        .onChangeCompat(of: currentLabelText) { _ in
                            DispatchQueue.main.async {
                                pillTextWidth = geo.size.width - (2 * capsuleSidePadding)
                            }
                        }
                }
            )
    }

    // MARK: - Geometry preference (measured item centers)

    @ViewBuilder
    private func geometryPreference(itemID: String) -> some View {
        GeometryReader { geo in
            Color.clear
                .preference(
                    key: FilmCarouselItemCenterKey.self,
                    value: [itemID: geo.frame(in: .named("FilmCarouselLocal")).midX]
                )
        }
    }

    // MARK: - Center tracking

    /// Fires on every scroll movement: keeps the live centered
    /// stock (and the live selection binding) in sync with the
    /// item nearest the center, and keeps pushing the snap and
    /// the auto-collapse out while the carousel is still moving
    /// - both only happen once it comes to rest.
    private func handleCentersChange(_ centers: [String: CGFloat], localCenterX: CGFloat, proxy: ScrollViewProxy) {
        itemCenters = centers

        if let item = nearestItemToCenter(localCenterX: localCenterX) {
            if item.base != liveCenterStock {
                liveCenterStock = item.base
                // Live selection write - one per stock step, and
                // never during a programmatic scroll (the
                // original only wrote its store from select()
                // and the snap; the passing labels during a
                // programmatic scroll must not rewrite the
                // loaded stock). Also never before the initial
                // positioning completes: at cold start the
                // unscrolled first copy sits under the pill,
                // and its nearest stock is not a user choice.
                if didCompleteInitialPositioning && !isProgrammaticSnap && selection != item.base {
                    selection = item.base
                }
                if isPickerActive {
                    triggerHapticAndClick()
                }
            }
        }

        if isPickerActive {
            cancelClose()
            scheduleCloseAfterRest()
        }
        scheduleSnapAfterRest(localCenterX: localCenterX, proxy: proxy)
        recenterIfNeeded(localCenterX: localCenterX, proxy: proxy)
    }

    private func nearestIndexToCenter(localCenterX: CGFloat) -> Int? {
        guard !itemCenters.isEmpty else { return nil }
        let nearestKey = itemCenters.min(by: { lhs, rhs in
            abs(lhs.value - localCenterX) < abs(rhs.value - localCenterX)
        })?.key
        guard let key = nearestKey else { return nil }
        return repeatedItems.firstIndex(where: { $0.id == key })
    }

    private func nearestItemToCenter(localCenterX: CGFloat) -> RepeatedItem? {
        guard let idx = nearestIndexToCenter(localCenterX: localCenterX) else { return nil }
        return repeatedItems[idx]
    }

    // MARK: - Selection

    private func select(item: RepeatedItem, proxy: ScrollViewProxy) {
        if selection != item.base {
            selection = item.base
        }
        cancelClose()
        labelsVisible = true
        isPickerActive = true
        withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
            maskProgress = 1
        }

        isProgrammaticSnap = true
        let targetID = idForMiddleCopy(item.base)
        withAnimation(.spring(response: snapDuration, dampingFraction: 0.85)) {
            proxy.scrollTo(targetID, anchor: .center)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + snapDuration) {
            isProgrammaticSnap = false
            liveCenterStock = nil
        }
    }

    /// External selection changes (stock grid pick, restored
    /// state): expand, scroll the new stock to the center, then
    /// auto-collapse - the original's current-module observer.
    private func handleExternalSelection(_ newStock: FilmStockID, proxy: ScrollViewProxy) {
        if isProgrammaticSnap { return }
        if newStock == liveCenterStock { return }  // our own live write
        if isMenuOpen { return }  // the menu-close handler centers it

        cancelClose()
        labelsVisible = true
        isPickerActive = true
        withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
            maskProgress = 1
        }

        isProgrammaticSnap = true
        let targetID = idForMiddleCopy(newStock)
        withAnimation(.spring(response: snapDuration, dampingFraction: 0.85)) {
            proxy.scrollTo(targetID, anchor: .center)
        }
        cancelClose()
        scheduleCloseAfterRest()
        DispatchQueue.main.asyncAfter(deadline: .now() + snapDuration) {
            isProgrammaticSnap = false
            liveCenterStock = nil
        }
    }

    private func handleAppear(proxy: ScrollViewProxy) {
        labelsVisible = false
        isPickerActive = false
        maskProgress = 0
        if deviceSupportsHaptics() { selectionFeedback.prepare() }
        isProgrammaticSnap = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            withAnimation(.easeOut(duration: 0.20)) {
                let targetID = idForMiddleCopy(selection)
                proxy.scrollTo(targetID, anchor: .center)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.30) {
                isProgrammaticSnap = false
                // The restored stock is centered; from here
                // on, scroll-derived writes are user intent.
                didCompleteInitialPositioning = true
            }
        }
    }

    // MARK: - Snap / close scheduling (local original)

    private func cancelClose() {
        closeWorkItem?.cancel()
        closeWorkItem = nil
    }

    private func scheduleClose(after delay: TimeInterval) {
        cancelClose()
        let work = DispatchWorkItem {
            labelsVisible = false
            isPickerActive = false
            withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
                maskProgress = 0
            }
            liveCenterStock = nil
        }
        closeWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func scheduleCloseAfterRest() {
        scheduleClose(after: restDebounceDelay + extraDelayAfterTouchUp)
    }

    private func cancelSnap() {
        snapWorkItem?.cancel()
        snapWorkItem = nil
    }

    private func scheduleSnapAfterRest(localCenterX: CGFloat, proxy: ScrollViewProxy) {
        cancelSnap()
        let work = DispatchWorkItem {
            guard didCompleteInitialPositioning, !isProgrammaticSnap else { return }
            guard let item = nearestItemToCenter(localCenterX: localCenterX) else { return }
            if selection != item.base {
                selection = item.base
            }

            isProgrammaticSnap = true
            withAnimation(.spring(response: snapDuration, dampingFraction: 0.90)) {
                proxy.scrollTo(item.id, anchor: .center)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + snapDuration) {
                isProgrammaticSnap = false
                liveCenterStock = nil
            }
        }
        snapWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + restDebounceDelay, execute: work)
    }

    private func recenterIfNeeded(localCenterX: CGFloat, proxy: ScrollViewProxy) {
        guard !stocks.isEmpty else { return }
        guard let nearestIdx = nearestIndexToCenter(localCenterX: localCenterX) else { return }
        let per = stocks.count
        let total = repeatedItems.count
        // If we get too close to the start or end copies, jump
        // back to the middle copy's instance of the same stock
        // (immediate, non-animated - the content is identical).
        if nearestIdx < per || nearestIdx >= total - per {
            let base = repeatedItems[nearestIdx].base
            let targetID = idForMiddleCopy(base)
            isProgrammaticSnap = true
            proxy.scrollTo(targetID, anchor: .center)
            DispatchQueue.main.async {
                isProgrammaticSnap = false
            }
        }
    }

    // MARK: - Drag gesture (expansion + drag-end select)

    private func dragGesture(localCenterX: CGFloat, proxy: ScrollViewProxy) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                // Tap bookkeeping first, before the menu guard:
                // a touch that stays within the threshold is a
                // tap, decided in onEnded.
                if !touchTracked {
                    touchTracked = true
                    touchWasTap = true
                    menuOpenAtTouchDown = isMenuOpen
                }
                if abs(value.translation.width) > 8 || abs(value.translation.height) > 8 {
                    touchWasTap = false
                }
                guard !isMenuOpen else { return }
                cancelClose()
                labelsVisible = true
                isPickerActive = true
                withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
                    maskProgress = 1
                }
                if deviceSupportsHaptics() { selectionFeedback.prepare() }
                cancelSnap()
            }
            .onEnded { value in
                let wasTap = touchWasTap
                let wasMenuOpen = menuOpenAtTouchDown
                touchTracked = false
                touchWasTap = false
                if isMenuOpen {
                    // The pill reads CLOSE while the grid is open
                    // and it IS the close button - but every other
                    // handler guards the open state out, so without
                    // this branch a tap on it did nothing at all
                    // (Jared, Dec 17, 2026). The grid's own layers
                    // leave the footer strip uncovered, so the
                    // touch reaches this gesture.
                    if wasTap {
                        let generator = UIImpactFeedbackGenerator(style: .medium)
                        generator.prepare()
                        generator.impactOccurred()
                        onCloseMenu?()
                    }
                    return
                }
                if wasTap && !wasMenuOpen {
                    // A tap on the carousel: open the stock grid
                    // (the container's tap gesture never receives
                    // the touch - see the note at the body). Skip
                    // the select/snap machinery: the grid opening
                    // settles the carousel via the isMenuOpen
                    // change handler.
                    let generator = UIImpactFeedbackGenerator(style: .medium)
                    generator.prepare()
                    generator.impactOccurred()
                    onOpenMenu?()
                    return
                }
                if let item = nearestItemToCenter(localCenterX: localCenterX) {
                    select(item: item, proxy: proxy)
                }
                cancelClose()
                scheduleCloseAfterRest()
            }
    }

    // MARK: - Helpers

    private func triggerHapticAndClick() {
        if deviceSupportsHaptics() {
            selectionFeedback.selectionChanged()
            selectionFeedback.prepare()
        }
        AudioClickPlayer.shared.playRandomClick()
    }

    private func deviceSupportsHaptics() -> Bool {
        #if targetEnvironment(simulator)
        return false
        #else
        if #available(iOS 13.0, *) {
            return CHHapticEngine.capabilitiesForHardware().supportsHaptics
        } else {
            return false
        }
        #endif
    }
}

// MARK: - Preview

#Preview {
    ZStack {
        Color.black.ignoresSafeArea()

        VStack {
            Spacer()

            FilmStockCarousel(
                stocks: FilmStockID.allCases,
                selection: .constant(.glacier200D),
                isPickerActive: .constant(false)
            )
            .padding(.horizontal)

            Spacer().frame(height: 100)
        }
    }
}
