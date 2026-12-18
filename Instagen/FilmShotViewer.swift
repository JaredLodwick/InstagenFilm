//
//  FilmShotViewer.swift
//  InstagenFilm
//
//  The full-page shot viewer. First restored 2026-12-17 from the
//  original Instagen app's MediaViewer design (see
//  src/Instagen/MediaViewer.swift - 3,331 lines, deleted in the
//  fork surgery, REMOVALS.md section 2) at Jared's direction: an
//  X close button top-left, a centered date pill, an ellipsis
//  menu top-right (Share / Delete), and paging across the roll's
//  shots in a page-style TabView.
//
//  Rebuilt 2026-12-18 around the original viewer's own
//  interaction core, which the first restoration only imitated
//  in outline (Jared: "our viewer is not the same one that I
//  had in the original app" - he was right). Then rebuilt again
//  the same day after his first test recording showed every
//  transition jumping instead of flowing. The lessons, now
//  structural:
//
//  - NO presentation transition of its own: the roll shows the
//    viewer as an overlay in its own hierarchy (the way the
//    original app showed MediaViewer over its gallery), so the
//    hero IS the presentation. A fullScreenCover's slide ran
//    underneath the hero and ate it, and its dismissal stacked
//    a second animation on the fly-home.
//  - ONE layout that morphs: the page is a stage over a details
//    scroll, and a single progress value (0 = fixed, 1 =
//    details) drives both frames. The print shrinks in place
//    while the record rises beneath it - the iOS Photos motion
//    from Jared's reference video. The first build swapped
//    whole view branches at the mode change, which cut.
//  - The hero's first frame is correct from initialization:
//    when a hero exists, the page is born with the print
//    sitting in the tapped cell and the stage hidden, so there
//    is no full-stage flash for the animation to chase.
//
//  The interactions themselves are the original's: the
//  vertical-drag state machine (VerticalDragObserver in the
//  source app, reborn as FilmStageView's pan handling) with its
//  thresholds and springs intact - pull down to dismiss (150pt
//  point of no return, flick 800, 400 with 50pt, slow drag 80),
//  swipe up past 60 to open the record, scroll back to the top
//  and pull a little further to close it again. Rotation is
//  allowed only in the fixed state; the details scroll locks
//  portrait (OrientationGate follows the mode). Pinch /
//  double-tap zoom lives in the stage itself, persistent, down
//  to grain level; while zoomed, pans move the image, never
//  the modes.
//
//  The per-shot sections (Stages grid, Lab Controls, share
//  zip) are the fork's own, carried over with their behavior
//  unchanged; they live in the details scroll.
//

import SwiftUI
import UIKit

struct FilmShotViewer: View {
    /// The roll's shots in grid order, snapshotted as the viewer
    /// opens; pages resolve their shots live from the store.
    let shotIDs: [UUID]
    let initialShotID: UUID
    /// Where the tapped roll cell sits (window coordinates) and
    /// what it shows, for the entry/exit hero. Nil when the roll
    /// could not provide them (the viewer then opens plainly).
    let heroSource: HeroSource?
    /// Remove the viewer (the roll takes its overlay down).
    /// There is no presentation to dismiss - the viewer is an
    /// overlay in the roll's hierarchy, so this is the only way
    /// out, and pages route their exits through the shell.
    let onClose: () -> Void

    struct HeroSource {
        let frame: CGRect
        let image: UIImage
    }

    @EnvironmentObject private var store: FilmRollStore

    @State private var orderedIDs: [UUID]
    @State private var selectedID: UUID
    /// Share zips reported up by each page as it builds them,
    /// keyed by shot, for the toolbar menu's Share item.
    @State private var shareURLs: [UUID: URL] = [:]
    @State private var showDeleteConfirm = false
    /// Bumped by the X button: the selected page answers it -
    /// flying home first when it has a hero, closing at once
    /// otherwise - so the X and the pull-down share one exit.
    @State private var closeNonce = 0

    init(shotIDs: [UUID], initialShotID: UUID,
         heroSource: HeroSource? = nil, onClose: @escaping () -> Void) {
        self.shotIDs = shotIDs
        self.initialShotID = initialShotID
        self.heroSource = heroSource
        self.onClose = onClose
        _orderedIDs = State(initialValue: shotIDs)
        _selectedID = State(initialValue: initialShotID)
    }

    private var selectedShot: FilmShot? { store.shot(id: selectedID) }

    var body: some View {
        NavigationStack {
            TabView(selection: $selectedID) {
                ForEach(orderedIDs, id: \.self) { id in
                    FilmShotPage(
                        shotID: id,
                        isSelected: id == selectedID,
                        heroSource: id == initialShotID ? heroSource : nil,
                        closeNonce: closeNonce,
                        onClose: onClose,
                        onDeleted: { handleDeleted(id) },
                        onShareReady: { url in
                            if let url { shareURLs[id] = url }
                        }
                    )
                    .tag(id)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .background(Color.black)
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.hidden, for: .navigationBar)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Close", systemImage: "xmark") {
                        closeNonce += 1
                    }
                    .labelStyle(.iconOnly)
                    .foregroundStyle(.white)
                }
                ToolbarItem(placement: .principal) {
                    if let shot = selectedShot {
                        ToolbarTitlePill(
                            title: shot.capturedAt.formatted(date: .abbreviated,
                                                             time: .shortened),
                            style: .small)
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        if let url = shareURLs[selectedID] {
                            ShareLink(item: url) {
                                Label("Share", systemImage: "square.and.arrow.up")
                            }
                        }
                        Button(role: .destructive) {
                            showDeleteConfirm = true
                        } label: {
                            Label("Delete image", systemImage: "trash")
                        }
                    } label: {
                        Label("More", systemImage: "ellipsis")
                            .labelStyle(.iconOnly)
                    }
                    .buttonStyle(GlassCircleButtonStyle())
                    .foregroundStyle(.white)
                }
            }
            .alert("Delete this shot?", isPresented: $showDeleteConfirm) {
                Button("Delete", role: .destructive) {
                    let id = selectedID
                    store.deleteShot(id: id)
                    handleDeleted(id)
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("The developed print is removed. The negative is removed too, unless a re-developed entry still uses it.")
            }
        }
        // Pages drive the orientation gate by mode while the
        // viewer is up; leaving restores the app-wide portrait
        // lock whatever mode the last page was in.
        .onDisappear { OrientationGate.set(.portrait) }
    }

    /// After a deletion, land on a neighbouring page; close the
    /// viewer when nothing is left.
    private func handleDeleted(_ id: UUID) {
        guard let index = orderedIDs.firstIndex(of: id) else { return }
        orderedIDs.remove(at: index)
        shareURLs[id] = nil
        if orderedIDs.isEmpty {
            onClose()
        } else if selectedID == id {
            selectedID = orderedIDs[min(index, orderedIDs.count - 1)]
        }
    }
}

/// One page of the viewer: a single shot, in two modes that are
/// really one layout at two ends of a progress value.
///
/// FIXED (progress 0) is the original viewer's collapsed state
/// and the iOS Photos opening state: the print centered in a
/// stage exactly one screen tall, nothing scrollable, pull
/// down to dismiss, swipe up to open the record, device
/// rotation allowed. DETAILS (progress 1): the same stage,
/// shrunk to a header, over the freely scrolling record;
/// orientation locks to portrait; pulling past the top returns
/// to FIXED. Because both ends share one stage view and one
/// scroll view, the transition between them is the views
/// themselves moving - nothing is swapped, nothing reloads.
///
/// Presentation, chrome and paging live in FilmShotViewer; the
/// page reports its share zip up and asks the shell to close or
/// step aside when it is deleted.
private struct FilmShotPage: View {
    let shotID: UUID
    /// Only the selected page drives the orientation gate and
    /// answers the shell's close request (the TabView keeps
    /// neighbours alive).
    let isSelected: Bool
    /// The tapped cell's frame + image, initial page only.
    let heroSource: FilmShotViewer.HeroSource?
    /// The shell's X-button counter; the selected page answers
    /// an increment with its hero exit (or an immediate close).
    let closeNonce: Int
    /// Close the viewer (back to the roll) - the hero exit's
    /// last step, and the Lab Controls completion path.
    let onClose: () -> Void
    /// This shot was deleted from inside the page.
    let onDeleted: () -> Void
    /// The page's share zip is ready (for the toolbar menu).
    let onShareReady: (URL?) -> Void

    @EnvironmentObject private var store: FilmRollStore
    @EnvironmentObject private var lab: DevelopmentQueue

    /// The page's two states (see the type comment). The mode
    /// is the discrete truth (orientation, gesture ownership);
    /// modeProgress is its animated shadow and drives layout.
    private enum PageMode { case fixed, details }
    @State private var mode: PageMode = .fixed
    @State private var modeProgress: CGFloat = 0

    /// The fixed mode's vertical drag, driven by FilmStageView's
    /// pan recognizer exactly as the original's
    /// VerticalDragObserver drove its page.
    @State private var dragTranslation: CGSize = .zero

    // Entry / exit hero state. heroProgress 0 = the print sits
    // in the tapped cell, 1 = it fills its stage. When a hero
    // exists the page is BORN at 0 with the overlay visible and
    // the stage hidden (see init) - the first frame is already
    // the animation's first frame.
    @State private var heroVisible: Bool
    @State private var heroProgress: CGFloat
    @State private var entryHeroPlayed = false
    @State private var exiting = false
    /// The drag offset captured at the dismissal fling, blended
    /// out as the hero flies home so the handoff doesn't jump.
    @State private var exitDragStart: CGFloat = 0
    @State private var exitDragBlend: CGFloat = 0

    @State private var showDeleteConfirmation = false
    @State private var redevelopedNotice = false
    @State private var shareZipURL: URL?
    @State private var showGrainCloud = false
    /// The stage currently expanded inside the Stages card (nil =
    /// the thumbnail grid). Replaced the segmented stage picker on
    /// 2026-12-17: one grid, tap to open, tap again to close.
    @State private var expandedStage: StageTab?
    /// Lab Controls stay closed until the Re-develop button in the
    /// action stack opens them (2026-12-17).
    @State private var showLabControls = false
    /// Display aspect (width / height) of the stage expanded
    /// inside the Stages card, read from the file header; 2:3
    /// until known, then the file's true shape.
    @State private var expandedStageAspect: CGFloat = 2.0 / 3.0
    /// Display aspect (width / height) of the print, from its
    /// file header; 2:3 until known. Sizes the DETAILS header.
    @State private var headerAspect: CGFloat = 2.0 / 3.0

    /// The stages the Stages section switches between, in picker
    /// order: the "normal photo" (Apple's processed rendering of
    /// the same capture) when the shot kept one; the Raw stage
    /// (the decoded input, shown positive for inspection - it was
    /// labelled "Negative" until dev-data pass 2, which was a lie
    /// that confused everyone); the Negative - the developed film
    /// rendered AS a negative, inverted with the stock's base +
    /// mask; and the Developed pre-print output.
    private enum StageTab: String, CaseIterable, Identifiable {
        case normal = "Normal"
        case raw = "Raw"
        case negative = "Negative"
        case developed = "Developed"
        var id: String { rawValue }
    }

    init(shotID: UUID, isSelected: Bool,
         heroSource: FilmShotViewer.HeroSource?, closeNonce: Int,
         onClose: @escaping () -> Void, onDeleted: @escaping () -> Void,
         onShareReady: @escaping (URL?) -> Void) {
        self.shotID = shotID
        self.isSelected = isSelected
        self.heroSource = heroSource
        self.closeNonce = closeNonce
        self.onClose = onClose
        self.onDeleted = onDeleted
        self.onShareReady = onShareReady
        // The hero's first frame, from birth: print in the cell,
        // overlay up, stage hidden behind it.
        _heroVisible = State(initialValue: heroSource != nil)
        _heroProgress = State(initialValue: heroSource != nil ? 0 : 1)
    }

    private var shot: FilmShot? { store.shot(id: shotID) }

    var body: some View {
        Group {
            if let shot {
                pageRoot(for: shot)
            } else {
                // Deleted elsewhere (or from this view's own action).
                ContentUnavailableView("Shot removed", systemImage: "film.slash")
            }
        }
        .background(Color.black)
        .fullScreenCover(isPresented: $showGrainCloud) {
            if let shot, let developed = shot.developedFilename {
                // The cloud re-simulates the shot from its seed and
                // its effective stock (preset + stored auto-print
                // factors + its overrides), reading densities back
                // out of this print - the inversion must use the
                // exact print values that made the print.
                GrainCloudView(
                    seed: shot.seed,
                    stock: shot.effectiveStock,
                    imageURL: store.url(for: developed))
            }
        }
        .task(id: shotID) {
            // The share zip is page-level work: it builds in
            // whichever mode the page is in and reports up for
            // the toolbar menu.
            shareZipURL = nil
            if let shot, case .developed = shot.state {
                shareZipURL = buildShareZip(for: shot)
            }
            onShareReady(shareZipURL)
        }
        .task(id: shotID) {
            if let shot, let aspect = fileAspect(displayURL(for: shot)) {
                headerAspect = aspect
            }
        }
        .onAppear { applyOrientation() }
        .onChange(of: isSelected) { _, _ in applyOrientation() }
        .onChange(of: mode) { _, _ in applyOrientation() }
        .onChange(of: closeNonce) { _, _ in
            // The shell's X: the selected page flies home when
            // it has a hero, and closes at once otherwise.
            guard isSelected, !exiting else { return }
            if heroSource != nil {
                exitWithHero(fromDrag: .zero)
            } else {
                onClose()
            }
        }
    }

    /// Rotation follows the mode, Photos-style: the fixed stage
    /// may rotate with the device, the details scroll may not.
    /// Only the selected page drives the gate - the TabView
    /// keeps neighbouring pages alive off-screen.
    private func applyOrientation() {
        guard isSelected else { return }
        OrientationGate.set(mode == .fixed ? .allButUpsideDown : .portrait)
    }

    /// Switch modes, moving the layout's progress with the same
    /// spring - one motion, shared by the swipe-up, the
    /// pull-past-the-top return, and nothing else.
    private func setMode(_ newMode: PageMode) {
        withAnimation(.spring(response: 0.42, dampingFraction: 0.95)) {
            mode = newMode
            modeProgress = newMode == .details ? 1 : 0
            dragTranslation = .zero
        }
    }

    @ViewBuilder
    private func pageRoot(for shot: FilmShot) -> some View {
        GeometryReader { geo in
            ZStack {
                Color.black
                VStack(spacing: 0) {
                    stageBox(for: shot, in: geo.size)
                    detailsBox(for: shot, in: geo.size)
                }
                if heroVisible, let heroSource {
                    heroOverlay(heroSource,
                                in: geo.size,
                                origin: geo.frame(in: .global).origin)
                }
            }
        }
    }

    /// The print's height at the current end of the morph: the
    /// full screen when fixed, its natural aspect-fit height
    /// (capped at 55% of the screen) as the details header.
    private func stageHeight(in size: CGSize) -> CGFloat {
        let header = min(size.width / max(headerAspect, 0.2), size.height * 0.55)
        return size.height + (header - size.height) * modeProgress
    }

    // MARK: - The stage (both modes)

    /// The stage: FilmStageView at whatever height the morph
    /// gives it - its own layout refits the print every frame,
    /// so the shrink is the print itself moving, not a swap. The
    /// drag visuals (offset, scale, corner radius) are the
    /// original viewer's, computed from the drag translation;
    /// they only ever move in fixed mode, the only mode whose
    /// pan recognizer is live.
    @ViewBuilder
    private func stageBox(for shot: FilmShot, in size: CGSize) -> some View {
        let dy = dragTranslation.height
        let down = max(0, dy)
        let dragScale = max(0.9, 1.0 - (down / max(1, size.height)) * 0.2)
        let cornerRadius = 36 * min(down / 250, 1)
        let yOffset = dy >= 0 ? dy : dy * 0.3
        ZStack(alignment: .bottom) {
            FilmStageView(url: displayURL(for: shot),
                          dragTranslation: $dragTranslation,
                          cornerRadius: cornerRadius,
                          interactionEnabled: mode == .fixed,
                          onDragEnded: handleDragEnded)
                .frame(width: size.width, height: stageHeight(in: size))
                .opacity(heroVisible ? 0 : 1)
            if !isDeveloped(shot) {
                stateOverlay(for: shot)
                    .padding(.bottom, 28)
                    .opacity(heroVisible ? 0 : 1)
            }
        }
        .frame(width: size.width, height: stageHeight(in: size))
        .offset(y: yOffset)
        .scaleEffect(dragScale)
        .animation(.interactiveSpring(response: 0.3, dampingFraction: 0.95),
                   value: dragTranslation)
        .onAppear { playEntryHero() }
    }

    private func isDeveloped(_ shot: FilmShot) -> Bool {
        if case .developed = shot.state { return true }
        return false
    }

    /// The development state as a small floating capsule over
    /// the fixed stage (the full state rows, with delete, live
    /// in the details scroll).
    @ViewBuilder
    private func stateOverlay(for shot: FilmShot) -> some View {
        HStack(spacing: 8) {
            switch shot.state {
            case .developing(let progress):
                ProgressView(value: progress)
                    .tint(.white)
                    .frame(width: 90)
                Text("\(Int(progress * 100))%")
                    .font(.footnote.monospacedDigit())
                if let started = shot.developmentStartedAt {
                    ElapsedLabel(since: started)
                        .font(.footnote)
                }
            case .failed(let message):
                Image(systemName: "exclamationmark.triangle")
                Text(message)
                    .font(.footnote)
                    .lineLimit(1)
            default:
                ProgressView()
                    .tint(.white)
                Text("Waiting in the lab queue")
                    .font(.footnote)
            }
        }
        .foregroundStyle(.white.opacity(0.9))
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Capsule().fill(Color.black.opacity(0.55)))
    }

    /// The fixed mode's drag state machine - the original
    /// viewer's handleVerticalDragEnded, thresholds and springs
    /// intact, with its two exits renamed: dismiss (with the
    /// hero flying home when there is one) and expand (which
    /// opens the DETAILS scroll instead of a prompt panel).
    private func handleDragEnded(_ translation: CGSize, velocity: CGSize) {
        let y = translation.height
        let vY = velocity.height

        let shouldDismiss = y > 150
            || (vY > 800 && y > 20)
            || (vY > 400 && y > 50)
            || (y > 80 && vY >= 0)

        if shouldDismiss {
            let generator = UIImpactFeedbackGenerator(style: .light)
            generator.prepare()
            generator.impactOccurred()
            if heroSource != nil {
                exitWithHero(fromDrag: translation)
            } else {
                // The original's fling: keep travelling with the
                // flick's momentum, then close.
                withAnimation(.easeOut(duration: 0.2)) {
                    dragTranslation.height += max(200, vY * 0.15)
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                    onClose()
                }
            }
        } else if y < -60 || (y < 0 && vY < -600) {
            // Swipe up: open the record.
            setMode(.details)
        } else {
            // Settle back, with the original's elastic bounce for
            // a dismissal that didn't reach its threshold.
            let shouldBounce = y > 40
            withAnimation(.spring(response: shouldBounce ? 0.3 : 0.42,
                                  dampingFraction: shouldBounce ? 0.6 : 0.95)) {
                dragTranslation = .zero
            }
        }
    }

    // MARK: - The record (details)

    /// The details scroll: it owns the space the morph leaves
    /// under the stage - zero height when fixed, the rest of
    /// the screen when open - and its content is anchored to
    /// its top, so opening reads as the record rising into the
    /// space the shrinking print vacates. Scrolling back to the
    /// top and pulling a little further hands the page back to
    /// FIXED.
    @ViewBuilder
    private func detailsBox(for shot: FilmShot, in size: CGSize) -> some View {
        let height = (size.height - stageHeight(in: size)) * modeProgress
        ScrollView {
            detailsColumn(for: shot)
                .padding(16)
                .frame(width: size.width)
        }
        .frame(width: size.width, height: height)
        .clipped()
        .opacity(modeProgress)
        .allowsHitTesting(mode == .details)
        .onScrollGeometryChange(for: CGFloat.self) { geo in
            geo.contentOffset.y + geo.contentInsets.top
        } action: { _, offset in
            if offset < -55 {
                exitDetails()
            }
        }
    }

    private func exitDetails() {
        guard mode == .details else { return }
        let generator = UIImpactFeedbackGenerator(style: .light)
        generator.prepare()
        generator.impactOccurred(intensity: 0.5)
        setMode(.fixed)
    }

    /// Everything below the print, in the order the sheet-era
    /// detail and the first viewer restoration used: the record
    /// lines, the Stages card, Diagnostics, Lab Controls (closed
    /// until Re-develop opens them) and the action stack, with
    /// the state rows for shots still in the lab.
    @ViewBuilder
    private func detailsColumn(for shot: FilmShot) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            metadata(for: shot)

            stagesSection(for: shot)

            diagnosticsSection(for: shot)

            if case .developed = shot.state, showLabControls {
                // Closed by default; the Re-develop button in the
                // action stack below opens this panel. Running it
                // closes the viewer back to the roll.
                LabControlsView(shot: shot) {
                    onClose()
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
            }

            if case .developed = shot.state {
                actions(for: shot)
            } else if case .failed(let message) = shot.state {
                Label(message, systemImage: "exclamationmark.triangle")
                    .font(.footnote)
                    .foregroundStyle(.orange)
                deleteButton()
            } else {
                // Queued / developing: development is automatic and
                // continues in the background; nothing to do here
                // but watch, or throw the shot away.
                HStack(spacing: 8) {
                    if case .developing(let progress) = shot.state {
                        ProgressView(value: progress)
                            .tint(.white)
                        Text("\(Int(progress * 100))%")
                            .font(.footnote.monospacedDigit())
                        if let started = shot.developmentStartedAt {
                            ElapsedLabel(since: started)
                                .font(.footnote)
                        }
                    } else {
                        ProgressView()
                            .tint(.white)
                        Text("Waiting in the lab queue")
                            .font(.footnote)
                    }
                }
                .foregroundStyle(.white.opacity(0.8))
                deleteButton()
            }

            if redevelopedNotice {
                Text("Re-development queued - the new print appears as its own entry on the roll. The negative and this print are kept.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - Hero

    /// Entry: the print flies from the tapped cell into the
    /// stage. The page was born with the hero up (progress 0,
    /// stage hidden), so this only has to run the spring - no
    /// cover transition to wait out, the roll is right there
    /// under the overlay.
    private func playEntryHero() {
        guard heroSource != nil, !entryHeroPlayed else { return }
        entryHeroPlayed = true
        withAnimation(.spring(response: 0.5, dampingFraction: 0.86)) {
            heroProgress = 1
        } completion: {
            heroVisible = false
        }
    }

    /// Exit: the hero takes over from the stage (its drag offset
    /// blended out so the handoff doesn't jump) and flies back
    /// into the cell - which is genuinely visible, the viewer
    /// being an overlay on the roll - then the shell closes.
    private func exitWithHero(fromDrag translation: CGSize) {
        guard !exiting else { return }
        exiting = true
        exitDragStart = translation.height
        exitDragBlend = 1
        heroVisible = true
        heroProgress = 1
        dragTranslation = .zero
        withAnimation(.easeIn(duration: 0.3)) {
            heroProgress = 0
            exitDragBlend = 0
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            onClose()
        }
    }

    /// The hero image at heroProgress: its container interpolates
    /// between the tapped cell's frame and the stage's fit rect,
    /// and the image inside interpolates between the cell's
    /// cover-fill and the stage's fit - the two ends are the same
    /// photograph, so the morph never stretches it.
    @ViewBuilder
    private func heroOverlay(_ hero: FilmShotViewer.HeroSource,
                             in size: CGSize,
                             origin: CGPoint) -> some View {
        let t = heroProgress
        let iw = max(hero.image.size.width, 1)
        let ih = max(hero.image.size.height, 1)
        // The stage's fit rect, in page coordinates.
        let fitScale = min(size.width / iw, size.height / ih)
        let fitSize = CGSize(width: iw * fitScale, height: ih * fitScale)
        let fitRect = CGRect(x: (size.width - fitSize.width) / 2,
                             y: (size.height - fitSize.height) / 2,
                             width: fitSize.width, height: fitSize.height)
        // The cell's frame, converted from window coordinates.
        let src = CGRect(x: hero.frame.minX - origin.x,
                         y: hero.frame.minY - origin.y,
                         width: hero.frame.width, height: hero.frame.height)
        // The image's cover-fill inside the cell.
        let coverScale = max(src.width / iw, src.height / ih)
        let coverSize = CGSize(width: iw * coverScale, height: ih * coverScale)
        let coverOrigin = CGPoint(x: (src.width - coverSize.width) / 2,
                                  y: (src.height - coverSize.height) / 2)
        let cRect = CGRect(x: lerp(src.minX, fitRect.minX, t),
                           y: lerp(src.minY, fitRect.minY, t),
                           width: lerp(src.width, fitRect.width, t),
                           height: lerp(src.height, fitRect.height, t))
        let iSize = CGSize(width: lerp(coverSize.width, fitSize.width, t),
                           height: lerp(coverSize.height, fitSize.height, t))
        let iOrigin = CGPoint(x: lerp(coverOrigin.x, 0, t),
                              y: lerp(coverOrigin.y, 0, t))
        ZStack(alignment: .topLeading) {
            Image(uiImage: hero.image)
                .resizable()
                .frame(width: iSize.width, height: iSize.height)
                .offset(x: iOrigin.x, y: iOrigin.y)
        }
        .frame(width: cRect.width, height: cRect.height)
        .clipShape(RoundedRectangle(cornerRadius: lerp(6, 0, t),
                                    style: .continuous))
        .position(x: cRect.midX, y: cRect.midY)
        .offset(y: exiting ? exitDragStart * exitDragBlend : 0)
        .scaleEffect(exiting
            ? 1 - 0.08 * exitDragBlend * min(max(exitDragStart, 0) / 300, 1)
            : 1)
        .allowsHitTesting(false)
    }

    private func lerp(_ a: CGFloat, _ b: CGFloat, _ t: CGFloat) -> CGFloat {
        a + (b - a) * t
    }

    /// The roll file backing one Stages tab, when the shot has it.
    private func stageFile(for tab: StageTab, in shot: FilmShot) -> String? {
        switch tab {
        case .normal: return shot.normalPhotoFilename
        case .raw: return shot.debugDecodedFilename
        case .negative: return shot.debugNegativeFilename
        case .developed: return shot.debugDevelopedFilename
        }
    }

    private func stageCaption(for tab: StageTab) -> String {
        switch tab {
        case .normal:
            return "Normal - Apple's processed rendering of this capture (its own auto brightness, contrast and colour), kept for comparison"
        case .raw:
            return "Raw - the decoded input this print was developed from, shown positive for inspection"
        case .negative:
            return "Negative - the developed film as it looks on a lightbox: inverted, with the stock's base + orange mask (colour stocks)"
        case .developed:
            return "Developed - the engine's output before print finishing"
        }
    }

    /// The shot's pipeline stages as a two-column thumbnail grid
    /// inside one card - the thumbnail style the Diagnostics section
    /// used for two of them, now home to all four: Normal (Apple's
    /// rendering, when the shot kept one), Raw (the decoded input),
    /// Negative (the developed film rendered as a real negative -
    /// dev-data pass 2) and Developed (the pre-print output), each
    /// shown only when the shot has its file. Tapping a thumbnail
    /// expands that stage full-width inside the same card,
    /// pinch-zoomable like the print; tapping the expanded stage
    /// collapses back to the grid. (Replaced the segmented tab
    /// picker on 2026-12-17 at Jared's direction: one grid, tap to
    /// open, tap to close - no separate image view mode.)
    @ViewBuilder
    private func stagesSection(for shot: FilmShot) -> some View {
        let available = StageTab.allCases.filter { stageFile(for: $0, in: shot) != nil }
        if !available.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("Stages")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                if let expanded = expandedStage, available.contains(expanded),
                   let filename = stageFile(for: expanded, in: shot) {
                    ZoomableImageView(url: store.url(for: filename))
                        .aspectRatio(expandedStageAspect, contentMode: .fit)
                        .frame(maxWidth: .infinity)
                        .background(Color.white.opacity(0.05))
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                        .id(filename)
                        .task(id: filename) {
                            if let aspect = fileAspect(store.url(for: filename)) {
                                expandedStageAspect = aspect
                            }
                        }
                        .onTapGesture {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                expandedStage = nil
                            }
                        }
                    Text(stageCaption(for: expanded))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 12),
                                        GridItem(.flexible(), spacing: 12)],
                              alignment: .leading, spacing: 12) {
                        ForEach(available) { tab in
                            if let filename = stageFile(for: tab, in: shot) {
                                VStack(spacing: 4) {
                                    FilmFileImage(url: store.url(for: filename),
                                                  maxPixelSize: 800)
                                        .frame(maxWidth: .infinity)
                                        .frame(height: 110)
                                        .clipped()
                                        .clipShape(RoundedRectangle(cornerRadius: 8))
                                    Text(tab.rawValue)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                .contentShape(Rectangle())
                                .onTapGesture {
                                    withAnimation(.easeInOut(duration: 0.2)) {
                                        expandedStage = tab
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(Color.white.opacity(0.05))
            .clipShape(RoundedRectangle(cornerRadius: 12))
        }
    }

    /// A roll file's display aspect ratio (width / height) from its
    /// ImageIO header - no full decode. Files the engine writes are
    /// stored in display orientation; a file carrying an EXIF
    /// rotation (the Apple companion photo can) reports sensor
    /// dimensions instead, so orientations 5-8 swap the axes.
    private func fileAspect(_ url: URL?) -> CGFloat? {
        guard let url,
              let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = props[kCGImagePropertyPixelWidth] as? Double,
              let height = props[kCGImagePropertyPixelHeight] as? Double,
              width > 0, height > 0 else { return nil }
        let orientation = props[kCGImagePropertyOrientation] as? Int ?? 1
        return (5...8).contains(orientation)
            ? CGFloat(height / width)
            : CGFloat(width / height)
    }

    @ViewBuilder
    private func metadata(for shot: FilmShot) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            // The headline is the image's own name - the developed
            // print's file name, exactly as stored (and the name it
            // carries into Photos now that prints auto-save). The
            // film stock used to headline here; it is demoted to
            // the same level as the other record lines below
            // (2026-12-17).
            Text(shot.developedFilename ?? shot.previewFilename)
                .font(.headline)
                .foregroundStyle(.white)
            Text(shot.capturedAt.formatted(date: .abbreviated, time: .shortened))
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Text(shot.stockID.displayName)
                .font(.caption)
                .foregroundStyle(.secondary)
            if let source = shot.redevelopedFrom, store.shot(id: source) != nil {
                Text("Re-developed from another entry on this roll")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Text(shot.negativeIsRAW ? "RAW negative kept" : "No RAW negative (processed capture)")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    /// Pipeline diagnostics: the per-stage record the lab wrote during
    /// development. This is how pipeline bugs get localized - see
    /// docs/film-pipeline.md. (The stage thumbnails that used to sit
    /// here moved to the Stages card, which shows all four stages in
    /// the same thumbnail style - no image appears twice.)
    @ViewBuilder
    private func diagnosticsSection(for shot: FilmShot) -> some View {
        if let diagnostics = shot.diagnostics {
            VStack(alignment: .leading, spacing: 8) {
                Text("Diagnostics")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                Text(diagnostics)
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.75))
                    .textSelection(.enabled)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(Color.white.opacity(0.05))
            .clipShape(RoundedRectangle(cornerRadius: 12))
        }
    }

    /// The Share button sends the shot's debug bundle as a single ZIP
    /// (ShareLink carries one item) so a shot can be handed straight
    /// from the phone to a debugging session (Jared's workflow
    /// request, 2026-12-15). The package is deliberately SLIM
    /// (2026-12-16): chat share targets cap attachments at 25 MB and
    /// the full-size stage PNGs alone blew past that, so the zip
    /// carries downscaled JPEGs (long edge <= 1600 px, quality 0.8)
    /// of the print and the stage renders - enough to judge look
    /// and balance, which is what the bundle is for - plus the
    /// diagnostics text. Since the development-data pass it also
    /// carries `normal-photo.jpg` (same downscale) whenever the shot
    /// kept Apple's processed rendering, so every package holds the
    /// reference the print is judged against; dev-data pass 2 added
    /// the negative view, the clean develop, the CMY separations,
    /// the halation mask and a print-vs-normal delta map on the
    /// same terms. The full-resolution
    /// print, the stage PNGs and the DNG negative stay in the roll
    /// on the device; Save to Photos and the roll itself are
    /// unaffected. Built when the detail view appears; nil if
    /// anything essential is missing.
    private func buildShareZip(for shot: FilmShot) -> URL? {
        var entries: [(name: String, url: URL)] = []

        /// A roll file downscaled to a slim (long edge <= 1600 px)
        /// image, or nil when it is missing/unreadable.
        func slimImage(_ sourceFilename: String?) -> UIImage? {
            guard let sourceFilename else { return nil }
            return FilmFileImage.downsampledImage(at: store.url(for: sourceFilename),
                                                  maxPixelSize: 1600)
        }

        /// Downscale one roll file to a slim JPEG next to the zip and
        /// add it as an entry. A stage that cannot be converted is
        /// simply left out - the diagnostics text still goes.
        func slimJPEG(_ sourceFilename: String?, entryName: String) {
            guard let image = slimImage(sourceFilename),
                  let data = image.jpegData(compressionQuality: 0.8) else { return }
            let url = store.url(for: "\(shot.id.uuidString)-share-\(entryName)")
            guard (try? data.write(to: url, options: .atomic)) != nil else { return }
            entries.append((entryName, url))
        }

        slimJPEG(shot.developedFilename, entryName: "print.jpg")
        slimJPEG(shot.normalPhotoFilename, entryName: "normal-photo.jpg")
        slimJPEG(shot.debugDecodedFilename, entryName: "stage-decoded-negative.jpg")
        slimJPEG(shot.debugDevelopedFilename, entryName: "stage-developed-pre-print.jpg")
        slimJPEG(shot.debugNegativeFilename, entryName: "negative.jpg")
        slimJPEG(shot.debugCleanFilename, entryName: "clean.jpg")
        slimJPEG(shot.debugLayersFilename, entryName: "layers-cmy.jpg")
        slimJPEG(shot.debugHalationFilename, entryName: "halation.jpg")

        // Delta map: our print against the normal photo, aligned
        // (dev-data pass 2). Only when the shot kept a normal
        // photo; the diagnostics line reports n/a otherwise.
        var deltaLine = "deltaVsNormal: n/a"
        if let printImage = slimImage(shot.developedFilename),
           let normalImage = slimImage(shot.normalPhotoFilename),
           let delta = Self.deltaComparison(print: printImage, normal: normalImage),
           let data = delta.image.jpegData(compressionQuality: 0.8) {
            let url = store.url(for: "\(shot.id.uuidString)-share-delta.jpg")
            if (try? data.write(to: url, options: .atomic)) != nil {
                entries.append(("delta.jpg", url))
                func f(_ v: Float) -> String { String(format: "%+.3f", Double(v)) }
                deltaLine = "deltaVsNormal: mean (\(f(delta.mean.x)), \(f(delta.mean.y)), \(f(delta.mean.z))) display units (print - normal; delta.jpg is the difference x4 around mid-grey)"
            }
        }

        let normalPhotoLine: String
        if shot.normalPhotoFilename != nil {
            normalPhotoLine = "normalPhoto: companion saved (Apple processed rendering)"
        } else if shot.dngFilename == nil {
            normalPhotoLine = "normalPhoto: none (companion-only shot - companion was the input)"
        } else {
            normalPhotoLine = "normalPhoto: none (not delivered)"
        }

        var text = """
        InstagenFilm shot diagnostics
        id: \(shot.id.uuidString)
        captured: \(shot.capturedAt.formatted(date: .abbreviated, time: .standard))
        stock: \(shot.stockID.displayName)  seed: \(shot.seed)
        negative: \(shot.negativeIsRAW ? "RAW (DNG kept)" : "processed companion only")
        \(normalPhotoLine)
        \(deltaLine)

        """
        text += shot.diagnostics ?? "(no diagnostics recorded)"
        text += """

        Share package note: the images in this zip are downscaled JPEGs
        (long edge <= 1600 px) so the package stays small enough to send.
        When present, normal-photo.jpg is Apple's own processed rendering
        of the same capture - its full auto brightness, contrast and
        colour pipeline - kept alongside our negative stages and print
        so tuning decisions run on complete data. Also when present:
        negative.jpg is the developed film rendered as a negative
        (lightbox view, orange mask on colour stocks), clean.jpg is
        the grain-free expected-activation develop through the same
        print factors, layers-cmy.jpg is the three dye-layer
        separations (C | M | Y), halation.jpg is the halation
        extraction mask, and delta.jpg is the print-vs-normal
        difference map (x4 around mid-grey). The full-resolution
        print and stage renders stay in the roll on this device, and
        the RAW negative (DNG) is kept in the roll only - it is not
        included in this zip.

        """
        let textURL = store.url(for: "\(shot.id.uuidString)-diagnostics.txt")
        guard (try? text.write(to: textURL, atomically: true, encoding: .utf8)) != nil else { return nil }
        entries.append(("diagnostics.txt", textURL))
        guard !entries.isEmpty else { return nil }
        let zipURL = store.url(for: "InstagenFilm-shot-\(shot.id.uuidString.prefix(8)).zip")
        return ZipArchive.write(entries: entries, to: zipURL) ? zipURL : nil
    }

    /// Print-vs-normal comparison for the share package (dev-data
    /// pass 2): the normal photo center-cropped to the print's
    /// aspect and resized onto the print's pixel size (the print
    /// IS a center crop of the same frame to that aspect, so the
    /// regions correspond - exact per-pixel registration is not
    /// guaranteed, the map is for reading WHERE and HOW MUCH the
    /// two renderings diverge, not for measurement), then a
    /// per-pixel difference map in display space: mid-grey (128)
    /// where the two agree, lighter where our print is brighter,
    /// darker where it is darker, differences amplified x4 and
    /// clamped. Also returns the per-channel mean difference in
    /// display units (print - normal, each in -1...1). Both input
    /// images come from the same ImageIO downsample path, so both
    /// are in display orientation. Nil on any conversion failure.
    private static func deltaComparison(print printImage: UIImage,
                                        normal normalImage: UIImage)
        -> (image: UIImage, mean: SIMD3<Float>)? {
        guard let printPixels = rgbaBytes(of: printImage),
              let normalPixels = alignedRGBABytes(of: normalImage,
                                                  targetWidth: printPixels.width,
                                                  targetHeight: printPixels.height)
        else { return nil }
        let count = printPixels.width * printPixels.height
        var out = [UInt8](repeating: 0, count: count * 4)
        var sums = SIMD3<Double>(repeating: 0)
        for i in 0..<count {
            let base = i * 4
            for channel in 0..<3 {
                let d = Float(printPixels.bytes[base + channel])
                      - Float(normalPixels[base + channel])
                sums[channel] += Double(d)
                out[base + channel] = UInt8(clamping: Int((128 + d * 4).rounded()))
            }
            out[base + 3] = 255
        }
        guard let image = imageFromRGBABytes(out, width: printPixels.width,
                                             height: printPixels.height) else { return nil }
        let mean = SIMD3<Float>(Float(sums.x / Double(count) / 255),
                                Float(sums.y / Double(count) / 255),
                                Float(sums.z / Double(count) / 255))
        return (image, mean)
    }

    /// An image's pixels as RGBA8 sRGB bytes, row 0 = the image's
    /// top row (the same bitmap-context convention PrintDensitySampler
    /// documents: memory row 0 is the drawn image's top row).
    private static func rgbaBytes(of image: UIImage)
        -> (width: Int, height: Int, bytes: [UInt8])? {
        guard let cgImage = image.cgImage else { return nil }
        let width = cgImage.width
        let height = cgImage.height
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let ok = bytes.withUnsafeMutableBytes { raw -> Bool in
            guard let base = raw.baseAddress,
                  let context = bitmapContext(base: base, width: width, height: height)
            else { return false }
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return ok ? (width, height, bytes) : nil
    }

    /// The image center-cropped to the target aspect and drawn at
    /// the target pixel size, as RGBA8 sRGB bytes in the same
    /// convention as rgbaBytes. The crop is centered, so the draw
    /// offset is symmetric and the bitmap context's vertical flip
    /// cancels: the buffer reads back upright, aligned with the
    /// print's buffer.
    private static func alignedRGBABytes(of image: UIImage,
                                         targetWidth: Int, targetHeight: Int) -> [UInt8]? {
        guard let cgImage = image.cgImage,
              targetWidth > 0, targetHeight > 0 else { return nil }
        let sourceW = CGFloat(cgImage.width)
        let sourceH = CGFloat(cgImage.height)
        let targetAspect = CGFloat(targetWidth) / CGFloat(targetHeight)
        let sourceAspect = sourceW / sourceH
        var cropW = sourceW
        var cropH = sourceH
        if sourceAspect > targetAspect {
            cropW = sourceH * targetAspect
        } else if sourceAspect < targetAspect {
            cropH = sourceW / targetAspect
        }
        let scale = CGFloat(targetWidth) / cropW
        let drawRect = CGRect(x: -(sourceW - cropW) / 2 * scale,
                              y: -(sourceH - cropH) / 2 * scale,
                              width: sourceW * scale,
                              height: sourceH * scale)
        var bytes = [UInt8](repeating: 0, count: targetWidth * targetHeight * 4)
        let ok = bytes.withUnsafeMutableBytes { raw -> Bool in
            guard let base = raw.baseAddress,
                  let context = bitmapContext(base: base, width: targetWidth, height: targetHeight)
            else { return false }
            context.interpolationQuality = .high
            context.draw(cgImage, in: drawRect)
            return true
        }
        return ok ? bytes : nil
    }

    private static func bitmapContext(base: UnsafeMutableRawPointer,
                                      width: Int, height: Int) -> CGContext? {
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.noneSkipLast.rawValue
            | CGBitmapInfo.byteOrder32Big.rawValue
        return CGContext(data: base, width: width, height: height,
                         bitsPerComponent: 8, bytesPerRow: width * 4,
                         space: colorSpace, bitmapInfo: bitmapInfo)
    }

    private static func imageFromRGBABytes(_ bytes: [UInt8],
                                           width: Int, height: Int) -> UIImage? {
        var copy = bytes
        return copy.withUnsafeMutableBytes { raw -> UIImage? in
            guard let base = raw.baseAddress,
                  let context = bitmapContext(base: base, width: width, height: height),
                  let cgImage = context.makeImage() else { return nil }
            return UIImage(cgImage: cgImage)
        }
    }

    @ViewBuilder
    private func actions(for shot: FilmShot) -> some View {
        VStack(spacing: 12) {
            // No Save to Photos button: every finished print saves
            // itself to the Photos library at develop time
            // (DevelopmentQueue.savePrintToPhotosLibrary).
            if let shareZipURL {
                ShareLink(item: shareZipURL) {
                    Label("Share", systemImage: "square.and.arrow.up")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            }

            // Re-develop: opens the Lab Controls panel above (closed
            // by default). Running the panel's Run Re-develop button
            // closes this viewer back to the roll, where the new
            // print is seen developing.
            Button {
                withAnimation(.easeInOut(duration: 0.25)) {
                    showLabControls.toggle()
                }
            } label: {
                Label(showLabControls ? "Hide Lab Controls" : "Re-develop",
                      systemImage: showLabControls ? "chevron.up" : "slider.horizontal.3")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)

            // The grain cloud: fly through this print's emulsion,
            // from the whole frame down to a single crystal.
            Button {
                showGrainCloud = true
            } label: {
                Label("Grain Cloud", systemImage: "atom")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)

            // Re-develop: same negative, different emulsion. Creates a
            // NEW roll entry (replace-with-new-entry semantics) - this
            // entry and its print are not modified.
            Menu {
                ForEach(FilmStockID.allCases.filter { $0 != shot.stockID }) { stockID in
                    Button(stockID.displayName) {
                        if lab.redevelop(shotID: shot.id, stockID: stockID) != nil {
                            redevelopedNotice = true
                        }
                    }
                }
            } label: {
                Label("Re-develop on another stock", systemImage: "arrow.triangle.2.circlepath")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)

            deleteButton()
        }
    }

    @ViewBuilder
    private func deleteButton() -> some View {
        Button(role: .destructive) {
            showDeleteConfirmation = true
        } label: {
            Label("Delete shot", systemImage: "trash")
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.bordered)
        .confirmationDialog("Delete this shot?",
                            isPresented: $showDeleteConfirmation,
                            titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                store.deleteShot(id: shotID)
                onDeleted()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The developed print is removed. The negative is removed too, unless a re-developed entry still uses it.")
        }
    }

    private func displayURL(for shot: FilmShot) -> URL? {
        // The HDR master when the shot has one: the detail view
        // asks its image view for EDR rendering, so the gain map
        // shows here, not just in Photos. The roll grid keeps
        // using the SDR JPEG (cheaper, and a thumbnail gains
        // nothing from headroom).
        if let hdr = shot.developedHDRFilename {
            return store.url(for: hdr)
        }
        if let developed = shot.developedFilename {
            return store.url(for: developed)
        }
        return store.url(for: shot.previewFilename)
    }
}



// MARK: - Stage

/// The fixed mode's stage: the print fitted to the screen,
/// with the viewer's gestures living on it directly - the role
/// the original app's VerticalDragObserver played, rebuilt
/// around a plain image view instead of a zoom scroll view so
/// one coordinator owns both the mode drag and the zoom:
///
/// - one-finger vertical pan (when not zoomed) drives the
///   page's drag translation, with the original's direction
///   commitment (10pt to decide; vertical when |dy| is 60%+ of
///   the movement) and its pager lock (the TabView's scroll
///   view, found by walking up, is disabled while a vertical
///   drag is committed, so paging never fights the drag);
/// - pinch zooms persistently, anchored at the pinch centroid,
///   clamped to about 12 screen points per image pixel (the
///   same ceiling ZoomableImageView uses); double-tap toggles
///   fit / 2.5x at the tap point;
/// - while zoomed, the same one-finger pan moves the image
///   instead of the page.
struct FilmStageView: UIViewRepresentable {
    let url: URL?
    @Binding var dragTranslation: CGSize
    var cornerRadius: CGFloat = 0
    /// False in DETAILS mode: every recognizer stands down so
    /// the details scroll owns the touches, and any zoom snaps
    /// back to fit - the header print is not a zoom surface.
    var interactionEnabled: Bool = true
    var onDragEnded: (CGSize, CGSize) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeUIView(context: Context) -> StageContainerView {
        let view = StageContainerView()
        view.backgroundColor = .clear
        let imageView = UIImageView()
        imageView.contentMode = .scaleToFill
        // EDR rendering, as in ZoomableImageView: an HDR master
        // shows its gain map here too. SDR images are unaffected.
        imageView.preferredImageDynamicRange = .high
        imageView.layer.masksToBounds = true
        imageView.isUserInteractionEnabled = false
        view.addSubview(imageView)

        let coordinator = context.coordinator
        coordinator.container = view
        coordinator.imageView = imageView
        view.onLayout = { [weak coordinator] in coordinator?.layout() }

        let pan = UIPanGestureRecognizer(target: coordinator,
                                         action: #selector(Coordinator.handlePan(_:)))
        pan.delegate = coordinator
        pan.maximumNumberOfTouches = 1
        pan.cancelsTouchesInView = false
        view.addGestureRecognizer(pan)
        coordinator.panGesture = pan

        let pinch = UIPinchGestureRecognizer(target: coordinator,
                                             action: #selector(Coordinator.handlePinch(_:)))
        pinch.delegate = coordinator
        pinch.cancelsTouchesInView = false
        view.addGestureRecognizer(pinch)
        coordinator.pinchGesture = pinch

        let doubleTap = UITapGestureRecognizer(target: coordinator,
                                               action: #selector(Coordinator.handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        doubleTap.delegate = coordinator
        view.addGestureRecognizer(doubleTap)
        coordinator.doubleTapGesture = doubleTap

        return view
    }

    func updateUIView(_ uiView: StageContainerView, context: Context) {
        context.coordinator.parent = self
        context.coordinator.setCornerRadius(cornerRadius)
        context.coordinator.setInteractionEnabled(interactionEnabled)
        context.coordinator.load(url: url)
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var parent: FilmStageView
        weak var container: StageContainerView?
        weak var imageView: UIImageView?
        weak var panGesture: UIPanGestureRecognizer?
        weak var pinchGesture: UIPinchGestureRecognizer?
        weak var doubleTapGesture: UITapGestureRecognizer?
        private var interactionEnabled = true
        private var loadedURL: URL?
        private var image: UIImage?

        // Fit + zoom state. The image view's bounds are the fit
        // size, its center carries the pan offset, and its
        // transform carries the zoom.
        private var fitSize: CGSize = .zero
        private var fitScale: CGFloat = 1
        private var zoomScale: CGFloat = 1
        private var pinchStartScale: CGFloat = 1
        private var panStartCenter: CGPoint = .zero

        // Mode-drag direction commitment (the original's).
        private enum Direction { case undetermined, vertical, horizontal }
        private var direction: Direction = .undetermined
        private var didHaptic = false
        private weak var pagerScrollView: UIScrollView?

        init(parent: FilmStageView) {
            self.parent = parent
        }

        // MARK: Loading + layout

        func load(url: URL?) {
            guard loadedURL != url else { return }
            loadedURL = url
            guard let url else { return }
            Task.detached(priority: .userInitiated) {
                let image = UIImage(contentsOfFile: url.path)
                await MainActor.run { [weak self] in
                    guard let self, self.loadedURL == url else { return }
                    self.image = image
                    self.imageView?.image = image
                    self.zoomScale = 1
                    self.layout()
                }
            }
        }

        func setCornerRadius(_ radius: CGFloat) {
            imageView?.layer.cornerRadius = radius
        }

        /// DETAILS mode takes the stage's gestures away. Standing
        /// down mid-flight must not fire the drag's end handler
        /// with a stale translation, so the direction commitment
        /// is cleared (and the page's translation zeroed) BEFORE
        /// the recognizers are disabled - their failure callbacks
        /// then see nothing committed and stay quiet. Any zoom
        /// resets to fit: the header is a header.
        func setInteractionEnabled(_ enabled: Bool) {
            guard enabled != interactionEnabled else { return }
            interactionEnabled = enabled
            if !enabled {
                if direction == .vertical {
                    parent.dragTranslation = .zero
                    direction = .undetermined
                    unlockPager()
                }
                if isZoomed {
                    resetZoom(animated: true)
                }
            }
            panGesture?.isEnabled = enabled
            pinchGesture?.isEnabled = enabled
            doubleTapGesture?.isEnabled = enabled
        }

        func layout() {
            guard let container, let imageView, let image,
                  container.bounds.width > 0, container.bounds.height > 0
            else { return }
            fitScale = min(container.bounds.width / max(image.size.width, 1),
                           container.bounds.height / max(image.size.height, 1))
            fitSize = CGSize(width: image.size.width * fitScale,
                             height: image.size.height * fitScale)
            imageView.bounds = CGRect(origin: .zero, size: fitSize)
            if zoomScale <= 1.001 {
                imageView.center = CGPoint(x: container.bounds.midX,
                                           y: container.bounds.midY)
                imageView.transform = .identity
            } else {
                clampCenter(animated: false)
            }
        }

        // MARK: Zoom geometry

        private var maxZoom: CGFloat { max(2, 12 / max(fitScale, 0.001)) }
        private var isZoomed: Bool { zoomScale > 1.05 }

        /// Zoom to `newZoom`, keeping the image point under the
        /// centroid fixed: that point sits at center + v * zoom,
        /// so center moves to centroid - v * newZoom with
        /// v = (centroid - center) / zoom.
        private func setZoom(_ newZoom: CGFloat, anchoredAt centroid: CGPoint) {
            guard let imageView else { return }
            let clamped = min(max(newZoom, 1), maxZoom)
            guard clamped != zoomScale else { return }
            let center = imageView.center
            let v = CGPoint(x: (centroid.x - center.x) / zoomScale,
                            y: (centroid.y - center.y) / zoomScale)
            zoomScale = clamped
            imageView.transform = CGAffineTransform(scaleX: clamped, y: clamped)
            imageView.center = CGPoint(x: centroid.x - v.x * clamped,
                                       y: centroid.y - v.y * clamped)
            clampCenter(animated: false)
        }

        private func clampCenter(animated: Bool) {
            guard let container, let imageView else { return }
            let scaled = CGSize(width: fitSize.width * zoomScale,
                                height: fitSize.height * zoomScale)
            let mid = CGPoint(x: container.bounds.midX, y: container.bounds.midY)
            let maxDX = max(0, (scaled.width - container.bounds.width) / 2) + 24
            let maxDY = max(0, (scaled.height - container.bounds.height) / 2) + 24
            var center = imageView.center
            center.x = min(max(center.x, mid.x - maxDX), mid.x + maxDX)
            center.y = min(max(center.y, mid.y - maxDY), mid.y + maxDY)
            if animated {
                UIView.animate(withDuration: 0.3, delay: 0,
                               usingSpringWithDamping: 0.85,
                               initialSpringVelocity: 0) {
                    imageView.center = center
                }
            } else {
                imageView.center = center
            }
        }

        private func resetZoom(animated: Bool) {
            guard let container, let imageView else { return }
            zoomScale = 1
            let mid = CGPoint(x: container.bounds.midX, y: container.bounds.midY)
            if animated {
                UIView.animate(withDuration: 0.35, delay: 0,
                               usingSpringWithDamping: 0.8,
                               initialSpringVelocity: 0) {
                    imageView.transform = .identity
                    imageView.center = mid
                }
            } else {
                imageView.transform = .identity
                imageView.center = mid
            }
        }

        // MARK: Pager lock

        private func lockPager() {
            if pagerScrollView == nil {
                pagerScrollView = findPagerScrollView()
            }
            pagerScrollView?.isScrollEnabled = false
        }

        private func unlockPager() {
            pagerScrollView?.isScrollEnabled = true
        }

        /// The first scroll view above the stage is the TabView's
        /// pager (the details scroll is a sibling subtree, never
        /// an ancestor) - the original's findTabViewScrollView.
        private func findPagerScrollView() -> UIScrollView? {
            var current = container?.superview
            while let view = current {
                if let scroll = view as? UIScrollView { return scroll }
                current = view.superview
            }
            return nil
        }

        // MARK: Gestures

        @objc func handlePan(_ gesture: UIPanGestureRecognizer) {
            guard let view = gesture.view else { return }
            let translation = gesture.translation(in: view)
            let velocity = gesture.velocity(in: view)

            switch gesture.state {
            case .began:
                panStartCenter = imageView?.center ?? .zero
                direction = .undetermined
                didHaptic = false
            case .changed:
                if isZoomed {
                    // Pan the image, not the page.
                    imageView?.center = CGPoint(x: panStartCenter.x + translation.x,
                                                y: panStartCenter.y + translation.y)
                    return
                }
                if direction == .undetermined {
                    let absX = abs(translation.x)
                    let absY = abs(translation.y)
                    if absX > 10 || absY > 10 {
                        if absY / (absX + absY) > 0.6 {
                            direction = .vertical
                            lockPager()
                            if translation.y > 10 && !didHaptic {
                                let generator = UIImpactFeedbackGenerator(style: .light)
                                generator.impactOccurred(intensity: 0.5)
                                didHaptic = true
                            }
                        } else {
                            direction = .horizontal
                        }
                    }
                }
                if direction == .vertical {
                    parent.dragTranslation = CGSize(width: translation.x,
                                                    height: translation.y)
                }
            case .ended, .cancelled, .failed:
                if isZoomed {
                    clampCenter(animated: true)
                } else if direction == .vertical {
                    parent.onDragEnded(CGSize(width: translation.x,
                                              height: translation.y),
                                       CGSize(width: velocity.x,
                                              height: velocity.y))
                }
                unlockPager()
                direction = .undetermined
            default:
                break
            }
        }

        @objc func handlePinch(_ gesture: UIPinchGestureRecognizer) {
            guard let view = gesture.view else { return }
            switch gesture.state {
            case .began:
                pinchStartScale = zoomScale
                // A pinch supersedes any mode drag in flight.
                if direction == .vertical {
                    parent.dragTranslation = .zero
                    direction = .undetermined
                    unlockPager()
                }
                lockPager()
            case .changed:
                setZoom(pinchStartScale * gesture.scale,
                        anchoredAt: gesture.location(in: view))
            case .ended, .cancelled, .failed:
                if zoomScale <= 1.02 {
                    resetZoom(animated: true)
                } else {
                    clampCenter(animated: true)
                }
                unlockPager()
            default:
                break
            }
        }

        @objc func handleDoubleTap(_ gesture: UITapGestureRecognizer) {
            guard let view = gesture.view else { return }
            let point = gesture.location(in: view)
            if isZoomed {
                resetZoom(animated: true)
            } else {
                UIView.animate(withDuration: 0.35, delay: 0,
                               usingSpringWithDamping: 0.8,
                               initialSpringVelocity: 0) { [weak self] in
                    self?.setZoom(2.5, anchoredAt: point)
                }
            }
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            if gestureRecognizer is UIPinchGestureRecognizer { return true }
            if let pan = gestureRecognizer as? UIPanGestureRecognizer, !isZoomed {
                // Strongly horizontal belongs to the pager (the
                // original's rule).
                let velocity = pan.velocity(in: pan.view)
                let absX = abs(velocity.x)
                let absY = abs(velocity.y)
                if absX > absY * 1.5 && absY < 200 { return false }
            }
            return true
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            if gestureRecognizer is UIPinchGestureRecognizer
                || other is UIPinchGestureRecognizer {
                return true
            }
            if direction == .vertical { return false }
            return true
        }
    }
}

/// A plain container that reports its layout passes - rotation
/// and mode changes resize the stage without SwiftUI re-invoking
/// updateUIView for a pure frame change (the same trap
/// ZoomableImageView's bounds observation works around).
private final class StageContainerView: UIView {
    var onLayout: (() -> Void)?

    override func layoutSubviews() {
        super.layoutSubviews()
        onLayout?()
    }
}
