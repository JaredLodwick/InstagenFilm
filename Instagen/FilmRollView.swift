//
//  FilmRollView.swift
//  InstagenFilm
//
//  The roll library: every shot on the roll, with its development
//  state. Development is background work (DevelopmentQueue), so this
//  is where the user watches it happen - queued, developing with
//  progress and elapsed time, developed, or failed. Tapping a shot
//  opens the full-page viewer (FilmShotViewer): Share, Delete, and
//  Re-develop on a different stock (the DNG negative is kept, so a
//  shot can be printed again on another emulsion). Developed prints
//  save themselves to Photos - there is no save button anywhere.
//
//  Presented from the camera screen's roll button as an overlay
//  coupled to the camera page: one shared offset (owned by the
//  camera screen) slides the camera up off the top as the roll
//  rises, and back down as it leaves - the two pages move as one
//  sheet (Jared, 2026-12-20). The camera session stops while it
//  is up. The way back is the X in the toolbar or a pull down
//  from the top of the grid (the pull is the roll's own - the
//  grid's scroll view swallows it otherwise; the gap predates
//  the fork, it was in the original app too).
//  Reads the store and lab from the environment (injected at the
//  app root in InstagenFilmApp).
//

import SwiftUI
import ImageIO
import UIKit
import UIKit

/// The viewer's photo zone: the band between the viewer
/// header's bottom and the bottom safe area. A print
/// centres vertically in this band, not in the raw screen
/// (Jared, 2026-12-19: prints rode high because the stage
/// centred in the page, which starts at the screen's top
/// but runs short of its bottom). Shared by the two places
/// that place a print: the hero's landing frame (below)
/// and the stage's centre shift (FilmShotViewer).
enum ViewerZone {
    /// The zone's vertical centre, in screen coordinates:
    /// the centre of the whole screen. The header is an
    /// overlay floating above the viewer - it does not take
    /// a band out of the screen, so it does not move the
    /// centre (Jared, 2026-12-20: prints were centring in
    /// the screen minus the header height). The stage and
    /// the hero flight both read this, so they stay locked.
    static var centerY: CGFloat {
        UIScreen.main.bounds.height / 2
    }
}

struct FilmRollView: View {
    @EnvironmentObject private var store: FilmRollStore
    /// The roll's vertical offset, owned by the camera screen:
    /// the same value positions this view, counter-slides the
    /// camera page and receives this view's pull gesture, so
    /// the two pages always move together.
    @Binding var pullOffset: CGFloat
    /// Ask the camera screen to close the roll: it animates
    /// the shared offset home and unmounts this view.
    var requestClose: () -> Void
    @State private var selectedShotID: UUID?
    /// Global frames of the grid cells, reported up by the cells
    /// themselves - the hero flight starts from the tapped
    /// cell's frame.
    @State private var cellFrames: [UUID: CGRect] = [:]
    /// The hero flight's raw material: the tapped cell's shot,
    /// frame and a downsample of its print. The roll flies it
    /// into the viewer and home again - the viewer itself owns
    /// no hero state (2026-12-18: the hero moved here after the
    /// in-viewer version silently never played).
    @State private var heroShotID: UUID?
    @State private var heroImage: UIImage?
    @State private var heroFrame: CGRect?
    /// 0 = in the cell, 1 = in the stage.
    @State private var heroProgress: CGFloat = 1
    @State private var heroFlying = false
    /// The drag height the print was released at; the exit
    /// flight starts there and blends it out.
    @State private var heroExitDrag: CGFloat = 0
    /// The viewer overlay's fade at close: the backdrop and
    /// chrome dissolve instead of snapping off when the
    /// viewer is removed (Jared's note, 2026-12-19).
    @State private var viewerFade: Double = 1
    /// The shot currently on stage in the viewer, reported up
    /// by the viewer - the hero only flies home to its own shot.
    @State private var viewerShotID: UUID?

    /// The Gallery filter (restored with the Gallery
    /// header itself, 2026-12-20): nil shows every stock.
    @State private var stockFilter: FilmStockID? = nil

    private var filteredShots: [FilmShot] {
        guard let stockFilter else { return store.shots }
        return store.shots.filter { $0.stockID == stockFilter }
    }

    /// One filter-menu row's label, stretched across the
    /// whole cell: a bare Text or Label in a Menu button
    /// hit-tests only its own glyph box, so most taps on
    /// the row showed the glow and missed (Jared,
    /// 2026-12-20). The full-width frame and the explicit
    /// content shape make the entire row tappable.
    @ViewBuilder
    private func filterRowLabel(_ title: String, checked: Bool) -> some View {
        Group {
            if checked {
                Label(title, systemImage: "checkmark")
            } else {
                Text(title)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }

    /// Stocks actually on the roll, in the order their
    /// newest shots appear.
    private var presentStocks: [FilmStockID] {
        var seen: [FilmStockID] = []
        for shot in store.shots where !seen.contains(shot.stockID) {
            seen.append(shot.stockID)
        }
        return seen
    }

    /// Pull-to-dismiss (see rollPullGesture): whether the
    /// pull owns the current drag, and the grid content's
    /// offset in its scroll view (0 at rest at the top,
    /// negative once scrolled up). The pull distance itself
    /// lives in the shared pullOffset above.
    @State private var pullEngaged = false
    @State private var scrollMinY: CGFloat = 0

    private let columns = [
        GridItem(.flexible(), spacing: 2),
        GridItem(.flexible(), spacing: 2),
        GridItem(.flexible(), spacing: 2),
    ]

    var body: some View {
        NavigationStack {
            Group {
                if store.shots.isEmpty {
                    ContentUnavailableView {
                        Label("No film yet", systemImage: "film")
                    } description: {
                        Text("Shots you take appear here and develop automatically.")
                    }
                } else if filteredShots.isEmpty {
                    ContentUnavailableView {
                        Label("Nothing on this stock", systemImage: "film")
                    } description: {
                        Text("The Gallery filter is set to a stock with no shots left. Clear it to see the whole roll.")
                    }
                } else {
                    ScrollView(showsIndicators: false) {
                        LazyVGrid(columns: columns, spacing: 2) {
                            ForEach(filteredShots) { shot in
                                FilmShotCell(shot: shot,
                                             heroHidden: selectedShotID != nil
                                                 && viewerShotID == shot.id)
                                    .onTapGesture {
                                        openShot(shot)
                                    }
                            }
                        }
                        .padding(2)
                        .background {
                            // The grid's top edge inside the
                            // scroll view: how the pull gesture
                            // knows the grid is at its top.
                            GeometryReader { geo in
                                Color.clear.preference(
                                    key: RollScrollOffsetKey.self,
                                    value: geo.frame(in: .named("rollGridScroll")).minY)
                            }
                        }
                        .onPreferenceChange(CellFramePreferenceKey.self) { frames in
                            cellFrames = frames
                        }
                    }
                    .coordinateSpace(name: "rollGridScroll")
                    .scrollDisabled(pullEngaged)
                }
            }
            .background(Color.black)
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.hidden, for: .navigationBar)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbar {
                // The way back to the camera. The roll used to be
                // a sheet with a swipe-down escape; as a full-page
                // cover it needs its own close button, in the same
                // chrome as the viewer's (2026-12-17 - the first
                // full-page build shipped without one and trapped
                // Jared in the gallery).
                ToolbarItem(placement: .topBarLeading) {
                    Button("Close", systemImage: "xmark") {
                        requestClose()
                    }
                    .labelStyle(.iconOnly)
                    .foregroundStyle(.white)
                }

                // The original Gallery header, restored
                // (Jared, 2026-12-20): the title is the
                // pill, and the trailing button is the
                // filter - the same chrome family as the
                // viewer's header, so the two screens read
                // as one system. The fork's plain "Film
                // Roll" text title replaced it at some
                // point and took the filter with it.
                ToolbarItem(placement: .principal) {
                    ToolbarTitlePill(title: "Gallery", style: .medium)
                }

                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        // Plain buttons, not a Picker: the
                        // Picker-in-Menu rendering draws its
                        // rows twice while the menu's list
                        // scrolls - every label ghosted a row
                        // behind itself (Jared's recording,
                        // 2026-12-20). Buttons with a checkmark
                        // label on the current selection render
                        // the identical menu without the
                        // duplicated layer.
                        Button {
                            stockFilter = nil
                        } label: {
                            filterRowLabel("All stocks", checked: stockFilter == nil)
                        }
                        ForEach(presentStocks, id: \.self) { stock in
                            Button {
                                stockFilter = stock
                            } label: {
                                filterRowLabel(stock.displayName, checked: stockFilter == stock)
                            }
                        }
                    } label: {
                        Image(systemName: "line.3.horizontal.decrease")
                            .foregroundStyle(stockFilter == nil ? .white : .orange)
                    }
                    .buttonStyle(GlassCircleButtonStyle())
                }
            }
        }
        .simultaneousGesture(rollPullGesture)
        .onPreferenceChange(RollScrollOffsetKey.self) { scrollMinY = $0 }
        // The viewer is an overlay over the whole stack (nav bar
        // included), NOT a cover: a cover's own slide transition
        // ran underneath its hero animation and ate it, and
        // stacked a second animation on the fly-home (Jared's
        // test recording, 2026-12-18). As an overlay there is no
        // presentation animation at all - the hero IS the
        // presentation, the grid stays visible beneath the entry,
        // and the exit flies back into the real cell. The
        // original Instagen app presented its MediaViewer the
        // same way.
        .overlay {
            if let selectedShotID {
                FilmShotViewer(
                    shotIDs: filteredShots.map(\.id),
                    initialShotID: selectedShotID,
                    hasHero: heroShotID != nil,
                    heroFlying: heroFlying,
                    heroProgress: heroProgress,
                    heroImage: heroImage,
                    onExitRequested: handleExitRequested,
                    onSelectionChange: { viewerShotID = $0 })
                .transition(.identity)
                .opacity(viewerFade)
                .zIndex(1)
                // Full bleed: the viewer ignores the safe area,
                // so the stage (and the grain cloud over it)
                // runs edge to edge under the status bar and
                // the home indicator, with the toolbar floating
                // above the image - the Photos arrangement. It
                // also makes the stage's fit rect the hero
                // overlay's fit rect exactly (that overlay
                // already ignores the safe area), so flights
                // land on the stage's own pixels.
                .ignoresSafeArea()
            }
        }
        // The hero flight, above the viewer: the tapped cell's
        // image travelling between its cell and the stage rect,
        // over the grid the whole way.
        .overlay {
            if heroFlying, let heroImage, let heroFrame {
                heroOverlay(image: heroImage, frame: heroFrame)
                    .zIndex(2)
            }
        }
    }

    // MARK: Pull to dismiss

    /// Pull down from the top of the grid and the whole roll
    /// follows the finger, 1:1; let go past the threshold (or
    /// with a downward flick's momentum behind it) and it
    /// flies off the bottom back to the camera, otherwise it
    /// springs home. The drag is simultaneous with the grid's
    /// own scrolling and only ever engages from the very top
    /// on a downward pull; the moment it engages, the grid's
    /// scrolling is disabled so the two never fight over the
    /// same drag. Inert while the viewer or a hero flight is
    /// up - the viewer's own pull-down owns those drags.
    private var rollPullGesture: some Gesture {
        DragGesture(minimumDistance: 8)
            .onChanged { value in
                guard selectedShotID == nil, !heroFlying else { return }
                if !pullEngaged {
                    guard scrollMinY >= -0.5,
                          value.translation.height > 0 else { return }
                    pullEngaged = true
                }
                pullOffset = max(0, value.translation.height)
            }
            .onEnded { value in
                guard pullEngaged else { return }
                pullEngaged = false
                if pullOffset > 130
                    || value.predictedEndTranslation.height > 300 {
                    // Hand the flight home to the camera
                    // screen: it animates the shared offset
                    // the rest of the way down (the camera
                    // page riding back in above) and unmounts
                    // the roll at the bottom.
                    requestClose()
                } else {
                    withAnimation(.spring(response: 0.35,
                                          dampingFraction: 0.85)) {
                        pullOffset = 0
                    }
                }
            }
    }

    // MARK: Hero flight

    /// Snapshot the cell's frame and image, present the viewer
    /// with its stage hidden, and fly the print up into place.
    private func openShot(_ shot: FilmShot) {
        let frame = cellFrames[shot.id]
        // The hero flies with the image the cell is already
        // showing: the grid decoded it into the shared cache,
        // so opening is a lookup, never a decode sitting on
        // the tap. The 800 px decode (the old behaviour) only
        // remains for a cell that never rendered.
        let url = store.url(for: shot.developedFilename ?? shot.previewFilename)
        let image = frame != nil
            ? (FilmFileImage.cachedImage(at: url, maxPixelSize: 800)
               ?? FilmFileImage.cachedImage(at: url, maxPixelSize: 600)
               ?? FilmFileImage.downsampledImage(at: url, maxPixelSize: 800))
            : nil
        AppLogger.shared.log(.info, "Viewer",
            "open shot \(shot.id.uuidString.prefix(8)): cellFrame=\(frame != nil) image=\(image != nil)")
        if let frame, let image {
            heroShotID = shot.id
            heroImage = image
            heroFrame = frame
            heroExitDrag = 0
            heroProgress = 0
            heroFlying = true
        } else {
            heroShotID = nil
            heroImage = nil
            heroFrame = nil
            heroFlying = false
        }
        viewerShotID = shot.id
        selectedShotID = shot.id
        if heroFlying {
            withAnimation(.spring(response: 0.5, dampingFraction: 0.86)) {
                heroProgress = 1
            } completion: {
                heroFlying = false
            }
        }
    }

    /// The viewer asks to leave. Fly home when the hero's own
    /// shot is on stage and still on the roll; otherwise just
    /// close. The flight starts at the drag height the print was
    /// released at and blends it out.
    private func handleExitRequested(dragHeight: CGFloat) {
        guard !heroFlying else { return }
        if let heroShotID, viewerShotID == heroShotID,
           store.shot(id: heroShotID) != nil {
            heroExitDrag = dragHeight
            heroFlying = true
            heroProgress = 1
            // The backdrop and chrome dissolve across the
            // flight, so nothing is left to snap off when
            // the print lands.
            withAnimation(.easeOut(duration: 0.25)) {
                viewerFade = 0
            }
            withAnimation(.easeIn(duration: 0.3)) {
                heroProgress = 0
            } completion: {
                removeViewer()
                heroFlying = false
                self.heroShotID = nil
                heroImage = nil
                heroFrame = nil
            }
        } else {
            closeViewer()
        }
    }

    /// Close with a fade: dissolve the viewer, then remove
    /// it. (The hero exit path runs the same fade alongside
    /// its flight and calls removeViewer() at the landing.)
    private func closeViewer() {
        withAnimation(.easeOut(duration: 0.25)) {
            viewerFade = 0
        } completion: {
            removeViewer()
        }
    }

    /// Take the viewer out of the hierarchy with no
    /// animation of its own - by now it is fully dissolved -
    /// and reset the fade for the next open.
    private func removeViewer() {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            selectedShotID = nil
            viewerFade = 1
        }
    }

    /// The flying print: its frame interpolates between the cell
    /// and the stage's fitted rect by heroProgress, with the exit
    /// drag blended out along the way.
    @ViewBuilder
    private func heroOverlay(image: UIImage, frame: CGRect) -> some View {
        GeometryReader { geo in
            let size = geo.size
            let aspect = image.size.width / max(image.size.height, 1)
            // The stage's fitted rect (aspectFit, vertically
            // centered) - the same math the original viewer used.
            let fitSize: CGSize = {
                if size.width / size.height > aspect {
                    return CGSize(width: size.height * aspect, height: size.height)
                }
                return CGSize(width: size.width, height: size.width / aspect)
            }()
            // Land centred in the photo zone (below the
            // header, above the bottom safe area) - the same
            // centre the stage holds, so the flight lands
            // exactly on the print the stage shows.
            let fitRect = CGRect(x: (size.width - fitSize.width) / 2,
                                 y: ViewerZone.centerY - fitSize.height / 2,
                                 width: fitSize.width, height: fitSize.height)
            let t = heroProgress
            let rect = CGRect(x: frame.minX + (fitRect.minX - frame.minX) * t,
                              y: frame.minY + (fitRect.minY - frame.minY) * t,
                              width: frame.width + (fitRect.width - frame.width) * t,
                              height: frame.height + (fitRect.height - frame.height) * t)
            // The flight's ends must match what they hand
            // off to (Jared, 2026-12-20: the close was
            // "not clean"): the cell is a square-cornered
            // 2:3 rectangle, so the flying print's corner
            // radius runs 0 at the cell to the stage's own
            // drag radius at the stage end (36 at a full
            // pull, 0 for a plain open/close); the scale
            // runs from 1 to the stage's drag scale at the
            // release height, by the stage's own formula;
            // and the image FILLS the interpolated rect
            // instead of stretching to it - mid-flight the
            // rect's aspect sits between the cell's and
            // the stage's, and a stretched image showed
            // that as a visible squash.
            let down = max(0, heroExitDrag)
            let stageRadius = 36 * min(down / 250, 1)
            let stageScale = max(0.9, 1 - (down / max(1, size.height)) * 0.2)
            Image(uiImage: image)
                .resizable()
                .aspectRatio(contentMode: .fill)
                .frame(width: rect.width, height: rect.height)
                .clipShape(RoundedRectangle(cornerRadius: stageRadius * t,
                                            style: .continuous))
                .scaleEffect(1 - (1 - stageScale) * t)
                .position(x: rect.midX, y: rect.midY)
                .offset(y: heroExitDrag * t)
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }
}

/// Grid cell frames (window coordinates), keyed by shot - the
/// raw material for the viewer's thumbnail hero.
/// The grid content's top edge within its scroll view,
/// reported by a background reader on the grid itself.
private struct RollScrollOffsetKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}

private struct CellFramePreferenceKey: PreferenceKey {
    static var defaultValue: [UUID: CGRect] = [:]
    static func reduce(value: inout [UUID: CGRect],
                       nextValue: () -> [UUID: CGRect]) {
        value.merge(nextValue()) { _, new in new }
    }
}

// MARK: - Grid cell

private struct FilmShotCell: View {
    let shot: FilmShot
    /// The viewer is open on this shot: the cell is the
    /// photo's home, not a second copy of it (see the
    /// opacity below).
    let heroHidden: Bool
    @EnvironmentObject private var store: FilmRollStore

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            // The cell's size comes from a clear 2:3 spacer; the
            // photo fills it as an overlay and is clipped to it.
            // (The old arrangement put aspectRatio(.fill) on the
            // image itself: a landscape print sized the view by
            // its own aspect, overflowed its column and slid
            // beneath the neighbouring cells.)
            Color.clear
                .aspectRatio(2.0 / 3.0, contentMode: .fit)
                .overlay {
                    FilmFileImage(url: displayURL, maxPixelSize: 600)
                }
                .clipped()

            switch shot.state {
            case .queued:
                stateBadge(icon: "clock", text: "Queued")
            case .developing(let progress):
                // The developing strip, cleaned up (Jared,
                // 2026-12-20): no flask icon, no linear bar,
                // no wrapping "Developing" word. A radial
                // ring carries the progress and animates as
                // it fills, the percentage sits beside it,
                // and the elapsed time stays for now, pinned
                // to the right.
                HStack(spacing: 5) {
                    ZStack {
                        Circle()
                            .stroke(Color.white.opacity(0.3), lineWidth: 2.5)
                        Circle()
                            .trim(from: 0, to: max(0, min(1, progress)))
                            .stroke(Color.white,
                                    style: StrokeStyle(lineWidth: 2.5,
                                                       lineCap: .round))
                            .rotationEffect(.degrees(-90))
                            .animation(.linear(duration: 0.3), value: progress)
                    }
                    .frame(width: 15, height: 15)
                    Text("\(Int(progress * 100))%")
                        .monospacedDigit()
                    Spacer(minLength: 4)
                    if let started = shot.developmentStartedAt {
                        ElapsedLabel(since: started)
                    }
                }
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.white)
                .padding(6)
                .padding(.top, 14)
                .frame(maxWidth: .infinity, alignment: .leading)
                // A gradient, not the old flat scrim with
                // its hard top edge (Jared, 2026-12-20): the
                // darkening fades in over the thumbnail and
                // pools under the text.
                .background(
                    LinearGradient(
                        colors: [Color.black.opacity(0),
                                 Color.black.opacity(0.55)],
                        startPoint: .top, endPoint: .bottom)
                )
            case .developed:
                stateBadge(icon: nil, text: shot.stockID.displayName)
            case .failed:
                stateBadge(icon: "exclamationmark.triangle", text: "Failed")
            }
        }
        .background(Color.white.opacity(0.05))
        // The same-object rule (Jared, 2026-12-20): while
        // the viewer is open on this shot, its cell fades
        // to black as the hero lifts off and stays hidden
        // until the close flight has landed and the viewer
        // is removed - the removal runs with animations
        // disabled, so the cell's return is a clean swap
        // with the hero's last frame, never two copies of
        // the photo overlapping. The frame preference below
        // stays live throughout: the flight home needs the
        // cell's frame while it is hidden.
        .opacity(heroHidden ? 0 : 1)
        .animation(.easeOut(duration: 0.18), value: heroHidden)
        // The tap shape is the cell's own rectangle, full
        // stop - never the union of whatever is inside.
        .contentShape(Rectangle())
        .background {
            GeometryReader { geo in
                Color.clear
                    .preference(key: CellFramePreferenceKey.self,
                                value: [shot.id: geo.frame(in: .global)])
            }
        }
    }

    /// Developed print if we have one, else the preview thumbnail of
    /// the undeveloped companion.
    private var displayURL: URL? {
        if let developed = shot.developedFilename {
            return store.url(for: developed)
        }
        return store.url(for: shot.previewFilename)
    }

    @ViewBuilder
    private func stateBadge(icon: String?, text: String) -> some View {
        HStack(spacing: 4) {
            if let icon { Image(systemName: icon) }
            Text(text)
        }
        .font(.caption2.weight(.semibold))
        .foregroundStyle(.white)
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .background(Color.black.opacity(0.55))
        .padding(6)
    }
}


/// Live elapsed-time label (mm:ss) for a developing shot.
/// Internal rather than private: the viewer's page
/// (FilmShotViewer.swift) shows it too.
struct ElapsedLabel: View {
    let since: Date

    var body: some View {
        TimelineView(.periodic(from: since, by: 1)) { context in
            let elapsed = max(0, context.date.timeIntervalSince(since))
            Text(String(format: "%d:%02d", Int(elapsed) / 60, Int(elapsed) % 60))
                .monospacedDigit()
        }
    }
}

/// Loads a JPEG from a file URL, downsampled via ImageIO (the
/// developed prints are full-resolution; the grid must not decode
/// them whole). Internal rather than private: the camera footer's
/// roll button loads its thumbnail through the same path.
///
/// Every decode lands in one shared cache, keyed by file and
/// requested size: the grid, the roll button, the viewer's hero
/// and its stage all ask for the same files, and reopening a
/// shot should be a lookup, not another decode. (Round 4: the
/// viewer used to re-decode everything on every open - the tap
/// froze, the hero flight's frames were eaten by the share-zip
/// build, and the stage decoded the full HDR master from
/// scratch each time.)
struct FilmFileImage: View {
    let url: URL?
    var maxPixelSize: Int = 1024

    @State private var image: UIImage?

    var body: some View {
        // The image is framed EXPLICITLY to the proposed size
        // inside a GeometryReader. A bare resizable +
        // scaledToFill chooses its own size: for a landscape
        // print in a portrait cell it picks a frame wider
        // than the cell, and while .clipped() hides the
        // overflow visually, hit testing follows the real
        // frame - the landscape cell stole taps from its
        // neighbours (Jared's field report, 2026-12-19).
        // Framed this way the layout size IS the proposal,
        // so the picture can never reach outside its cell.
        GeometryReader { geo in
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: geo.size.width, height: geo.size.height)
                    .clipped()
            } else {
                Color.clear
            }
        }
        .task(id: url) {
            guard let url else { image = nil; return }
            let size = maxPixelSize
            if let cached = Self.cachedImage(at: url, maxPixelSize: size) {
                image = cached
                return
            }
            image = nil
            image = await Task.detached(priority: .utility) {
                Self.downsampledImage(at: url, maxPixelSize: size)
            }.value
        }
    }

    // MARK: Shared decoded-image cache

    private static let cache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.totalCostLimit = 256 * 1024 * 1024
        cache.countLimit = 48
        return cache
    }()

    private static func cacheKey(_ url: URL, _ suffix: String) -> NSString {
        "\(url.path)#\(suffix)" as NSString
    }

    private static func pixelCost(of image: UIImage) -> Int {
        Int(image.size.width * image.scale * image.size.height * image.scale * 4)
    }

    /// The cached downsample for this file and size, if any -
    /// a lookup only, never a decode.
    static func cachedImage(at url: URL, maxPixelSize: Int) -> UIImage? {
        cache.object(forKey: cacheKey(url, "\(maxPixelSize)"))
    }

    static func downsampledImage(at url: URL, maxPixelSize: Int) -> UIImage? {
        if let cached = cachedImage(at: url, maxPixelSize: maxPixelSize) {
            return cached
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }
        let image = UIImage(cgImage: cgImage)
        cache.setObject(image, forKey: cacheKey(url, "\(maxPixelSize)"),
                        cost: pixelCost(of: image))
        return image
    }

    /// The cached full-resolution decode for this file, if any.
    static func cachedFullImage(at url: URL) -> UIImage? {
        cache.object(forKey: cacheKey(url, "full"))
    }

    /// Decode a file whole (the stage's HDR master keeps its
    /// gain map only when decoded whole) and cache the result,
    /// so a reopen never pays for the same decode twice.
    static func loadFullImage(at url: URL) -> UIImage? {
        if let cached = cachedFullImage(at: url) { return cached }
        guard let image = UIImage(contentsOfFile: url.path) else { return nil }
        cache.setObject(image, forKey: cacheKey(url, "full"),
                        cost: pixelCost(of: image))
        return image
    }
}

/// Minimal ZIP writer (STORED entries - the payloads are JPEG/PNG,
/// already compressed). Enough to bundle a shot's debug files into the
/// single item ShareLink can carry; no third-party dependency.
enum ZipArchive {
    static func write(entries: [(name: String, url: URL)], to destination: URL) -> Bool {
        var out = Data()
        var central = Data()
        var offset: UInt32 = 0
        for entry in entries {
            guard let data = try? Data(contentsOf: entry.url) else { return false }
            let name = Data(entry.name.utf8)
            let crc = crc32(data)
            let size = UInt32(data.count)
            func u16(_ v: UInt16) -> Data { var x = v.littleEndian; return Data(bytes: &x, count: 2) }
            func u32(_ v: UInt32) -> Data { var x = v.littleEndian; return Data(bytes: &x, count: 4) }
            var local = Data()
            local += u32(0x04034b50); local += u16(20); local += u16(0x0800)
            local += u16(0) // stored
            local += u16(0); local += u16(0) // time, date
            local += u32(crc); local += u32(size); local += u32(size)
            local += u16(UInt16(name.count)); local += u16(0)
            local += name
            out += local; out += data
            var dir = Data()
            dir += u32(0x02014b50); dir += u16(20); dir += u16(20); dir += u16(0x0800)
            dir += u16(0); dir += u16(0); dir += u16(0)
            dir += u32(crc); dir += u32(size); dir += u32(size)
            dir += u16(UInt16(name.count)); dir += u16(0); dir += u16(0)
            dir += u16(0); dir += u16(0); dir += u32(0); dir += u32(offset)
            dir += name
            central += dir
            offset += UInt32(local.count + data.count)
        }
        var end = Data()
        func u16(_ v: UInt16) -> Data { var x = v.littleEndian; return Data(bytes: &x, count: 2) }
        func u32(_ v: UInt32) -> Data { var x = v.littleEndian; return Data(bytes: &x, count: 4) }
        end += u32(0x06054b50); end += u16(0); end += u16(0)
        end += u16(UInt16(entries.count)); end += u16(UInt16(entries.count))
        end += u32(UInt32(central.count)); end += u32(offset); end += u16(0)
        out += central; out += end
        return (try? out.write(to: destination, options: .atomic)) != nil
    }

    private static func crc32(_ data: Data) -> UInt32 {
        var table: [UInt32] = (0..<256).map { i in
            var c = UInt32(i)
            for _ in 0..<8 { c = (c & 1) != 0 ? 0xEDB88320 ^ (c >> 1) : c >> 1 }
            return c
        }
        var crc: UInt32 = 0xFFFFFFFF
        for byte in data {
            crc = table[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8)
        }
        return crc ^ 0xFFFFFFFF
    }
}

/// Full-resolution zoomable image: pinch and double-tap zoom down to
/// grain level. The image view is pre-scaled to FIT the viewer at zoom
/// 1.0 (no initial zoom call to race layout), and UIScrollView only
/// rasterizes the visible region while zooming. At print resolution
/// (2688x4032) a single texture suffices; if prints go to full 48MP,
/// swap the image view for a CATiledLayer-backed one.
struct ZoomableImageView: UIViewRepresentable {
    let url: URL?

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UIScrollView {
        let scroll = UIScrollView()
        scroll.showsVerticalScrollIndicator = false
        scroll.showsHorizontalScrollIndicator = false
        scroll.delegate = context.coordinator
        scroll.showsHorizontalScrollIndicator = false
        scroll.showsVerticalScrollIndicator = false
        scroll.backgroundColor = .clear
        scroll.bouncesZoom = true
        let imageView = UIImageView()
        imageView.contentMode = .scaleAspectFit
        // Ask for EDR rendering: when the loaded file carries an
        // HDR gain map (the developed HDR master), the image view
        // may render its highlights past SDR white on this
        // display. SDR images are unaffected.
        imageView.preferredImageDynamicRange = .high
        imageView.isUserInteractionEnabled = true
        scroll.addSubview(imageView)
        context.coordinator.scrollView = scroll
        context.coordinator.imageView = imageView
        context.coordinator.observeBounds(of: scroll)
        let doubleTap = UITapGestureRecognizer(target: context.coordinator,
                                               action: #selector(Coordinator.handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        scroll.addGestureRecognizer(doubleTap)
        return scroll
    }

    static func dismantleUIView(_ uiView: UIScrollView, coordinator: Coordinator) {
        coordinator.stopObservingBounds()
    }

    func updateUIView(_ scroll: UIScrollView, context: Context) {
        context.coordinator.layout(bounds: scroll.bounds.size)
        guard context.coordinator.loadedURL != url else { return }
        context.coordinator.loadedURL = url
        guard let url else { return }
        Task.detached(priority: .userInitiated) {
            let image = UIImage(contentsOfFile: url.path)
            await MainActor.run {
                // No bounds passed: the fit must use the view's
                // LIVE size when the image lands, not the size it
                // had when the load started (the frame can change
                // in between - the aspect state settling, the sheet
                // finishing its presentation, a rotation).
                context.coordinator.setImage(image)
            }
        }
    }

    final class Coordinator: NSObject, UIScrollViewDelegate {
        weak var scrollView: UIScrollView?
        weak var imageView: UIImageView?
        var loadedURL: URL?
        private var lastBounds: CGSize = .zero
        private var fitScale: CGFloat = 1
        private var boundsObservation: NSKeyValueObservation?

        /// Re-run the fit whenever the scroll view's size actually
        /// changes. SwiftUI does not reliably re-invoke updateUIView
        /// for a pure frame change, and this view's frame changes
        /// under it in normal use: the detail's aspect state settles
        /// after the file header is read, and the viewer rotates.
        /// Without this, a landscape print kept the fit computed
        /// for the portrait startup frame - rendered oversized and
        /// shoved down-left by the stale centering inset (Jared's
        /// screenshots, 2026-12-17). Offset-only changes (scrolling)
        /// reach layout() too, which ignores an unchanged size.
        func observeBounds(of scroll: UIScrollView) {
            boundsObservation = scroll.observe(\.bounds, options: [.new]) { view, _ in
                // KVO delivers on the mutating thread (main here);
                // hop to be safe before touching layout state.
                DispatchQueue.main.async { [weak self] in
                    self?.layout(bounds: view.bounds.size)
                }
            }
        }

        func stopObservingBounds() {
            boundsObservation?.invalidate()
            boundsObservation = nil
        }

        func setImage(_ image: UIImage?) {
            imageView?.image = image
            lastBounds = .zero // force a fresh layout at the current bounds
            layout(bounds: scrollView?.bounds.size ?? .zero)
        }

        /// Computes the fit rect at zoom 1.0 and centers via contentInset.
        /// Re-fits on bounds change only while the user is at fit zoom.
        func layout(bounds: CGSize) {
            guard let scrollView, let imageView, let image = imageView.image,
                  bounds.width > 0, bounds.height > 0 else { return }
            let atFit = abs(scrollView.zoomScale - scrollView.minimumZoomScale) < 0.01
            if bounds != lastBounds {
                if lastBounds == .zero || atFit {
                    fitScale = min(bounds.width / image.size.width,
                                   bounds.height / image.size.height)
                    let display = CGSize(width: image.size.width * fitScale,
                                         height: image.size.height * fitScale)
                    imageView.frame = CGRect(origin: .zero, size: display)
                    scrollView.contentSize = display
                    scrollView.minimumZoomScale = 1
                    // Absolute ceiling: ~12 screen points per image pixel.
                    scrollView.maximumZoomScale = max(2, 12 / max(fitScale, 0.001))
                    scrollView.setZoomScale(1, animated: false)
                }
                lastBounds = bounds
            }
            centerContent()
        }

        private func centerContent() {
            guard let scrollView, let imageView else { return }
            let bounds = scrollView.bounds.size
            // bounds.size is the untransformed display size; frame would
            // already include the zoom transform.
            let content = CGSize(width: imageView.bounds.width * scrollView.zoomScale,
                                 height: imageView.bounds.height * scrollView.zoomScale)
            let x = max(0, (bounds.width - content.width) / 2)
            let y = max(0, (bounds.height - content.height) / 2)
            scrollView.contentInset = UIEdgeInsets(top: y, left: x, bottom: y, right: x)
        }

        func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView }

        func scrollViewDidZoom(_ scrollView: UIScrollView) { centerContent() }

        @objc func handleDoubleTap(_ gesture: UITapGestureRecognizer) {
            guard let scrollView, let imageView else { return }
            if scrollView.zoomScale > 1.05 {
                scrollView.setZoomScale(1, animated: true)
            } else {
                let point = gesture.location(in: imageView)
                let target = min(scrollView.maximumZoomScale, 6)
                let size = CGSize(width: scrollView.bounds.width / target,
                                  height: scrollView.bounds.height / target)
                let rect = CGRect(x: point.x - size.width / 2, y: point.y - size.height / 2,
                                  width: size.width, height: size.height)
                scrollView.zoom(to: rect, animated: true)
            }
        }
    }
}

/// The Lab Controls values as editable doubles, shared by the
/// per-shot panel and the global viewfinder sheet.
struct LabControlsDraft: Equatable {
    var exposure: Double = 1
    var contrast: Double = 0.95
    var lift: Double = 0.03
    var gamma: Double = 2.2
    var balR: Double = 1
    var balG: Double = 1
    var balB: Double = 1
    var halation: Double = 1
    var grain: Double = 1

    init(stock: FilmStock, overrides: FilmOverrides?) {
        exposure = Double(overrides?.exposureScale ?? 1)
        contrast = Double(overrides?.paperContrast ?? stock.paperContrast)
        lift = Double(overrides?.printLift ?? stock.printLift)
        gamma = Double(overrides?.displayGamma ?? stock.displayGamma)
        balR = Double(overrides?.balanceR ?? 1)
        balG = Double(overrides?.balanceG ?? 1)
        balB = Double(overrides?.balanceB ?? 1)
        halation = Double(overrides?.halationStrength ?? 1)
        grain = Double(overrides?.grainSize ?? 1)
    }

    func makeOverrides() -> FilmOverrides {
        var o = FilmOverrides()
        o.exposureScale = Float(exposure)
        o.paperContrast = Float(contrast)
        o.printLift = Float(lift)
        o.displayGamma = Float(gamma)
        o.balanceR = Float(balR)
        o.balanceG = Float(balG)
        o.balanceB = Float(balB)
        o.halationStrength = Float(halation)
        o.grainSize = Float(grain)
        return o
    }

    /// Overrides containing ONLY the fields the user actually
    /// moved away from the seed this draft was created with.
    /// The full makeOverrides() writes every field absolutely -
    /// including a paperContrast the user never touched, seeded
    /// from the stock or a previous snapshot - and any non-nil
    /// paperContrast makes the auto-print stage abstain from its
    /// contrast solve (the user's grade is absolute). That is
    /// the right rule for a DELIBERATE grade and the wrong one
    /// for a seeded default: through Dec 16 the global sheet's
    /// snapshot carried a seeded contrast 1.0 (written when only
    /// the grain slider had moved), so every fresh capture
    /// abstained and printed at the bare nominal grade - the
    /// flat chaise print (bug #8). Writing only moved fields
    /// keeps the rule exact: touch the contrast slider and your
    /// grade wins; never touch it and the lab keeps grading.
    func makeOverrides(since seed: LabControlsDraft) -> FilmOverrides {
        var o = FilmOverrides()
        if exposure != seed.exposure { o.exposureScale = Float(exposure) }
        if contrast != seed.contrast { o.paperContrast = Float(contrast) }
        if lift != seed.lift { o.printLift = Float(lift) }
        if gamma != seed.gamma { o.displayGamma = Float(gamma) }
        if balR != seed.balR { o.balanceR = Float(balR) }
        if balG != seed.balG { o.balanceG = Float(balG) }
        if balB != seed.balB { o.balanceB = Float(balB) }
        if halation != seed.halation { o.halationStrength = Float(halation) }
        if grain != seed.grain { o.grainSize = Float(grain) }
        return o
    }
}

/// The nine Lab Controls sliders, bound to a draft.
struct LabControlsSliders: View {
    @Binding var draft: LabControlsDraft

    var body: some View {
        VStack(spacing: 8) {
            row("Exposure", $draft.exposure, 0.25...4, "%.2fx")
            row("Contrast", $draft.contrast, 0.3...2.0)
            row("Lift", $draft.lift, 0...0.15, "%.3f")
            row("Gamma", $draft.gamma, 1.4...2.8)
            row("Balance R", $draft.balR, 0.3...3, "%.2fx")
            row("Balance G", $draft.balG, 0.3...3, "%.2fx")
            row("Balance B", $draft.balB, 0.3...3, "%.2fx")
            row("Halation", $draft.halation, 0...2, "%.2fx")
            row("Grain size", $draft.grain, 0.5...2.5, "%.2fx")
        }
    }

    private func row(_ label: String, _ value: Binding<Double>,
                     _ range: ClosedRange<Double>, _ format: String = "%.2f") -> some View {
        HStack(spacing: 10) {
            Text(label)
                .font(.caption)
                .foregroundStyle(.white.opacity(0.85))
                .frame(width: 76, alignment: .leading)
            Slider(value: value, in: range)
            Text(String(format: format, value.wrappedValue))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 44, alignment: .trailing)
        }
    }
}

/// Per-shot Lab Controls (shot detail): re-develops THIS shot in
/// place with the panel's settings. The tuning loop for a single
/// negative; the global defaults live in the viewfinder sheet.
/// The panel is closed by default - the detail's Re-develop button
/// opens it - and running it calls onRun, which dismisses the
/// viewer back to the roll so the new print is seen developing
/// (2026-12-17 flow).
struct LabControlsView: View {
    let shot: FilmShot
    /// Called after a run starts (the detail dismisses to the roll).
    var onRun: () -> Void = {}

    @EnvironmentObject private var lab: DevelopmentQueue

    @State private var draft = LabControlsDraft(stock: FilmStockID.tungsten800T.stock, overrides: nil)
    @State private var seed: LabControlsDraft? = nil
    @State private var didSeed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Lab Controls")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white)
            LabControlsSliders(draft: $draft)
            HStack(spacing: 10) {
                Button {
                    lab.redevelopInPlace(shotID: shot.id, overrides: draft.makeOverrides(since: seed ?? draft))
                    onRun()
                } label: {
                    Label("Run Re-develop", systemImage: "arrow.triangle.2.circlepath")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                Button("Reset") {
                    let fresh = LabControlsDraft(stock: shot.stockID.stock, overrides: nil)
                    draft = fresh
                    seed = fresh
                }
                .buttonStyle(.bordered)
            }
            Text("Re-develops this shot in place from its kept negative. Settings are saved on the shot. Running closes this viewer - watch the new print develop on the roll.")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color.white.opacity(0.05))
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .onAppear {
            if !didSeed {
                let seeded = LabControlsDraft(stock: shot.stockID.stock, overrides: shot.overrides)
                draft = seeded
                seed = seeded
                didSeed = true
            }
        }
    }
}

/// Global Lab Controls (viewfinder sheet): these settings become the
/// defaults for every photo captured from now on. Each capture
/// snapshots them onto its shot at enqueue time; edits here never
/// change shots already taken.
struct GlobalLabControlsView: View {
    let stock: FilmStock

    @EnvironmentObject private var settings: FilmLabSettings
    @Environment(\.dismiss) private var dismiss

    @State private var draft: LabControlsDraft
    @State private var seed: LabControlsDraft
    @State private var suppressNextWrite = false

    init(stock: FilmStock, initialOverrides: FilmOverrides?) {
        self.stock = stock
        let seeded = LabControlsDraft(stock: stock, overrides: initialOverrides)
        _draft = State(initialValue: seeded)
        _seed = State(initialValue: seeded)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text("Defaults for the loaded film (\(stock.name)). Every photo you capture uses these settings; each shot keeps a copy, so changing them later never alters older photos.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    LabControlsSliders(draft: $draft)
                    Button("Reset to stock defaults") {
                        suppressNextWrite = true
                        let fresh = LabControlsDraft(stock: stock, overrides: nil)
                        draft = fresh
                        seed = fresh
                        settings.overrides = nil
                    }
                    .buttonStyle(.bordered)
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
            }
            .background(Color.black)
            .navigationTitle("Lab Controls")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .preferredColorScheme(.dark)
        .onChange(of: draft) { _, newValue in
            if suppressNextWrite {
                suppressNextWrite = false
                return
            }
            settings.overrides = newValue.makeOverrides(since: seed)
        }
    }
}
