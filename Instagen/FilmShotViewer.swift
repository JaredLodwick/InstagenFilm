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
//  Round 3 (same day, after Jared's second test recording):
//  the hero moved OUT of the page and into the roll - the
//  in-page flight silently never played, and the roll is the
//  one view that owns both ends of it (the cell, and the
//  space above the grid), with no coordinate conversion to
//  get wrong. The page only hides its stage and fades its
//  black while the roll says a flight is in the air. DETAILS
//  also changed shape: the scroll is full-page under the
//  stage from the start, its column padded down by the
//  stage's current height, and in DETAILS the stage rides
//  the scroll's offset up and out - the photo scrolls with
//  the content, Photos-style, instead of pinning while text
//  slid underneath it. The pager locks in DETAILS, and a
//  pull down on the photo itself collapses back: the stage
//  is touch-transparent there, so the pull belongs to the
//  scroll.
//
//  Round 4 (same evening, Jared's test): the open was slow,
//  the flight invisible, and reopening cost exactly what
//  opening did. Three causes, all sitting on the open path:
//  the tap decoded the hero image synchronously; the page
//  built its share zip on the main actor the moment it
//  appeared, eating the flight's frames; and the stage
//  decoded the full HDR master from scratch every time,
//  with nothing cached anywhere. Now decoded images live
//  in one shared cache (FilmFileImage in the roll), the
//  hero flies with the cell's own cached pixels and stands
//  in as the stage's placeholder, the stage loads
//  progressively (cached downsample first, then the full
//  master, itself cached), and the zip builds late, off
//  the main actor, only when the print changed.
//
//  Round 5 (same evening): the grain cloud moves into the
//  stage. Opening a shot now background-prepares its cloud
//  (GrainCloudPreparer, utility priority - the open never
//  waits for it), and the stage reports its camera as it
//  zooms. Once the cloud is ready, the first stretch of
//  pinch crossfades the stage's print into an embedded
//  cloud driven by the stage's own magnification and
//  focus - a 1:1 lock, so the framing cannot drift - and
//  the cloud's internal handoff takes it from print to
//  grains as the dive deepens, exactly as in the
//  full-screen cloud (which now shares the same
//  preparation, and opens instantly after browsing).
//
//  Round 6 (same evening, Jared's test): two fixes. The
//  stage no longer fades out under the cloud - a fully
//  transparent UIKit view falls out of hit testing
//  entirely (alpha <= 0.01 is skipped), so the moment the
//  crossfade completed, the stage's pinch and pan died
//  with it and the dive stopped after one zoom. The cloud
//  is opaque at full fade, so the stage stays at full
//  opacity beneath it and nothing shows through. And the
//  viewer now ignores the safe area (see the roll's
//  overlay): stage and cloud run full bleed under the
//  floating toolbar instead of clipping at the status bar
//  and home indicator.
//
//  Round 7 (same evening, Jared's test): the round-6 safe
//  area fix expanded the shell but not its pages - the
//  shell's own navigation bar still inset the TabView, so
//  the bars stayed; the TabView now ignores the safe area
//  too, and the stage's fit finally equals the hero's.
//  Three zoom fixes ride along: the stage's depth cap
//  rises to the cloud's x3000 while a cloud is ready (the
//  print's own ~x82 cap otherwise); the pager locks while
//  the stage is zoomed, so a horizontal drag pans the
//  image instead of turning the page; and zoomed pans now
//  report the camera mid-drag, so the cloud follows the
//  pan instead of jumping at release. A magnification
//  pill (the full-screen cloud's HUD format) shows the
//  current depth while zoomed.
//
//  Round 8 (same evening, Jared's test): the round-7 pager
//  lock never held - PagerLock rewrites the pager's
//  isScrollEnabled on EVERY page render (locked = DETAILS
//  only), and zoom reports re-render the page constantly,
//  so each lock was undone within a frame and the pager
//  paged freely at x82. The lock now has exactly one
//  owner: PagerLock's condition covers DETAILS, zoomed
//  (magnification > x1.05) and an in-flight page drag, and
//  the stage no longer writes the pager's state for zoom
//  at all. The details scroll also stops showing its
//  scroll indicator (the tall bar Jared saw while
//  zooming).
//
//  Round 9 (same evening, Jared's video + direction to use
//  the standard components): paging while zoomed survived
//  rounds 7 and 8, so the lock moves to where this is
//  conventionally owned - the zoom view itself. PagerLock
//  is deleted; the stage's coordinator now owns the
//  pager's isScrollEnabled outright (locked while zoomed
//  or while its page is inert, released on dismantle),
//  and it finds the pager by fingerprint instead of by
//  first match: the ancestor scroll view with paging
//  enabled. Every lock change is logged, so the console
//  shows the receipt.
//
//  Round 10 (same evening, Jared's second video): the lock
//  DID engage during the pinch - and the pinch handler's
//  own end-of-gesture unlock, a leftover of the original
//  transient drag lock, released it the moment the fingers
//  lifted, while the state machine still believed it held
//  it. "After zooming in, if I drag it paginates" exactly.
//  All transient lock/unlock calls are deleted; the
//  gesture handlers now only move the state (zoomed,
//  inert, pinch in flight, vertical drag) and the one
//  applyPagerLock() reconciles the flag from it.
//
//  Round 11 (same evening, Jared's ask): pinch-to-close. A
//  pinch in that starts at fit is a close gesture - the
//  print shrinks with the fingers (damped) - and releasing
//  past x0.75 runs the page's normal exit, so the hero
//  flies the print back to its grid cell exactly as it
//  does for the pull-down. Short of the line, the print
//  springs back to fit.
//

import SwiftUI
import UIKit
import Metal
import MetalKit
import CoreMotion
import ImageIO

struct FilmShotViewer: View {
    /// The roll's shots in grid order, snapshotted as the viewer
    /// opens; pages resolve their shots live from the store.
    let shotIDs: [UUID]
    let initialShotID: UUID
    /// True when the roll has a hero image for the initial shot.
    let hasHero: Bool
    /// True while the roll's hero flight is in the air.
    let heroFlying: Bool
    /// The flight's progress (0 = in the cell, 1 = in the
    /// stage); the pages fade their black out with it so the
    /// grid shows through the flight.
    let heroProgress: CGFloat
    /// The image the flight carries, handed to the initial
    /// page's stage as its placeholder: the stage shows those
    /// pixels from its first frame, so the flight lands on the
    /// image it carried instead of on a blank stage waiting
    /// for a decode.
    let heroImage: UIImage?
    /// The user wants out. The value is the drag height at
    /// release (0 for button exits) so the roll's flight home
    /// can start where the print was let go.
    let onExitRequested: (CGFloat) -> Void
    /// Reports pager selection changes so the roll knows which
    /// shot is on stage (the hero only flies home to its own).
    let onSelectionChange: (UUID) -> Void

    @EnvironmentObject private var store: FilmRollStore

    /// Paper sheen preference, owned here so the More menu
    /// can change it while a photo is open: the value flows
    /// down into every page's stage and applies live.
    /// Persisted, so the choice survives between sessions.
    @AppStorage("settings.paperSheen") private var paperSheen: Bool = true
    @AppStorage("settings.paperSheenAmount") private var paperSheenAmount: Double = 3.0

    @State private var orderedIDs: [UUID]
    @State private var selectedID: UUID
    /// Share zips reported up by each page as it builds them,
    /// keyed by shot, for the toolbar menu's Share item.
    @State private var shareURLs: [UUID: URL] = [:]
    @State private var showDeleteConfirm = false
    /// Viewer chrome visibility: a single tap on the photo
    /// toggles the header (Close, date pill, More) in and
    /// out; a double tap is a zoom and never touches it
    /// (Jared, 2026-12-19).
    @State private var chromeHidden = false
    /// The selected page is showing its record: the
    /// header fades out for it, the same fade as the
    /// tap-to-hide chrome (Jared, 2026-12-20 - in the
    /// details the photo is a header itself and the
    /// viewer's chrome floating over it is noise).
    @State private var selectedPageInDetails = false
    /// The selected page's live backdrop drag factor,
    /// reported as it drags (see FilmShotPage's
    /// backdropOpacity): the shell's own backdrop fades
    /// with the same number, so the whole black behind
    /// the pager thins at one rate and the gallery shows
    /// through the pull-down.
    @State private var pageDragFade: Double = 1

    init(shotIDs: [UUID], initialShotID: UUID,
         hasHero: Bool, heroFlying: Bool, heroProgress: CGFloat,
         heroImage: UIImage?,
         onExitRequested: @escaping (CGFloat) -> Void,
         onSelectionChange: @escaping (UUID) -> Void) {
        self.shotIDs = shotIDs
        self.initialShotID = initialShotID
        self.hasHero = hasHero
        self.heroFlying = heroFlying
        self.heroProgress = heroProgress
        self.heroImage = heroImage
        self.onExitRequested = onExitRequested
        self.onSelectionChange = onSelectionChange
        _orderedIDs = State(initialValue: shotIDs)
        _selectedID = State(initialValue: initialShotID)
    }

    private var selectedShot: FilmShot? { store.shot(id: selectedID) }


    /// The top safe-area inset (status bar / Dynamic
    /// Island), read the same way ViewerZone reads it.
    private var topSafeInset: CGFloat {
        let scene = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }.first
        return scene?.windows.first { $0.isKeyWindow }?.safeAreaInsets.top ?? 59
    }

    /// The viewer's header as an overlay, not a toolbar
    /// (Jared, 2026-12-20): the toolbar version failed
    /// twice over - per-item opacity hid the date pill but
    /// never the Close and More buttons, and hiding the
    /// bar itself resized the stage under the photo. As an
    /// overlay above the pager it is a pure fade: the
    /// photo stays exactly where it is, and the header is
    /// what he described it as - a layer floating over the
    /// image.
    @ViewBuilder
    private var viewerHeader: some View {
        HStack(alignment: .center, spacing: 12) {
            Button {
                onExitRequested(0)
            } label: {
                Label("Close", systemImage: "xmark")
                    .labelStyle(.iconOnly)
            }
            .buttonStyle(GlassCircleButtonStyle())
            .foregroundStyle(.white)
            Spacer()
            if let shot = selectedShot {
                ToolbarTitlePill(
                    title: shot.capturedAt.formatted(date: .abbreviated,
                                                     time: .shortened),
                    style: .small)
            }
            Spacer()
            Menu {
                if let url = shareURLs[selectedID] {
                    ShareLink(item: url) {
                        Label("Share", systemImage: "square.and.arrow.up")
                    }
                }
                Divider()
                Toggle(isOn: $paperSheen) {
                    Label("Paper sheen", systemImage: "sparkles")
                }
                Menu {
                    Picker("Glint amount", selection: $paperSheenAmount) {
                        ForEach([1.0, 2.0, 3.0, 5.0, 8.0, 10.0], id: \.self) { pct in
                            Text("\(Int(pct))%").tag(pct)
                        }
                    }
                } label: {
                    Label("Glint amount: \(Int(paperSheenAmount.rounded()))%",
                          systemImage: "dial.medium")
                }
                .disabled(!paperSheen)
                Divider()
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
        .padding(.horizontal, 16)
        // The row is 44 tall (the pill and the glass
        // buttons all are), so padding by exactly the
        // inset centres it where a toolbar centres its
        // items - the gallery's included. The earlier +4
        // sat it a few points low against the gallery's
        // header (Jared, 2026-12-20: a slight
        // misalignment between the two headers).
        .padding(.top, topSafeInset)
        // Fades with the hero flights as well as the tap:
        // on the way in it arrives with the print, on the
        // way out it leaves with it, instead of sitting at
        // full strength over the gallery's own header
        // while the two cross (Jared, 2026-12-20: layering
        // oddities in the close animation).
        .opacity(((chromeHidden || selectedPageInDetails) ? 0 : 1)
                 * (heroFlying ? Double(heroProgress) : 1))
        .allowsHitTesting(!chromeHidden && !selectedPageInDetails)
        // The overlay's anchor frame already starts at the
        // safe area's top, so without this the inset above
        // was counted twice and the header sat a full
        // status-bar height too low (Jared, 2026-12-20:
        // "the header is not at the top of the screen
        // anymore"). Ignoring the top safe area puts the
        // header's own layout at the true screen top, where
        // the padding math belongs.
        .ignoresSafeArea(edges: .top)
    }
    var body: some View {
        NavigationStack {
            TabView(selection: $selectedID) {
                ForEach(orderedIDs, id: \.self) { id in
                    FilmShotPage(
                        shotID: id,
                        isSelected: id == selectedID,
                        hasHero: id == initialShotID && hasHero,
                        heroFlying: id == initialShotID && heroFlying,
                        heroProgress: heroProgress,
                        heroImage: id == initialShotID ? heroImage : nil,
                        onExitRequested: onExitRequested,
                        paperSheen: paperSheen,
                        paperSheenAmount: paperSheenAmount,
                        onDeleted: { handleDeleted(id) },
                        onShareReady: { url in
                            if let url { shareURLs[id] = url }
                        },
                        onToggleChrome: {
                            withAnimation(.easeInOut(duration: 0.25)) {
                                chromeHidden.toggle()
                            }
                        },
                        onModeChange: { isDetails in
                            if id == selectedID {
                                selectedPageInDetails = isDetails
                            }
                        },
                        onDragFadeChange: { fade in
                            if id == selectedID {
                                pageDragFade = fade
                            }
                        }
                    )
                    .tag(id)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            // The pages, not just the shell, ignore the safe
            // area: the shell's own navigation bar was still
            // insetting the pager, which is where the black
            // bars above and below the stage actually lived
            // (round 7). The toolbar floats over the image.
            .ignoresSafeArea()
            .background(Color.black.opacity(
                (heroFlying ? Double(heroProgress) : 1) * pageDragFade))
            .overlay(alignment: .top) { viewerHeader }
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.hidden, for: .navigationBar)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbarVisibility(.hidden, for: .navigationBar)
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
        .onChange(of: selectedID) { _, newValue in
            onSelectionChange(newValue)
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
            onExitRequested(0)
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
    /// Only the selected page drives the orientation gate (the
    /// TabView keeps neighbours alive).
    let isSelected: Bool
    /// Whether the roll has a hero for this page's shot (the
    /// initial page only): a drag dismissal then hands its
    /// release height up instead of flinging locally.
    let hasHero: Bool
    /// True while the roll's hero flight is in the air: the
    /// stage hides and the black fades so the flight plays
    /// over the grid.
    let heroFlying: Bool
    /// The flight's progress, for the black fade.
    let heroProgress: CGFloat
    /// The hero's image (initial page only): the stage's
    /// placeholder while its own file decodes.
    let heroImage: UIImage?
    /// Ask the roll to close the viewer; the value is the
    /// drag height at release (0 for non-drag exits).
    let onExitRequested: (CGFloat) -> Void
    /// Paper sheen preference, handed down by the shell
    /// (its More menu owns the controls, so a change applies
    /// live to the open photo): whether the stage's
    /// matte-print glint layer shows, and how many paper
    /// grains may glint (percent of cells).
    let paperSheen: Bool
    let paperSheenAmount: Double
    /// This shot was deleted from inside the page.
    let onDeleted: () -> Void
    /// The page's share zip is ready (for the toolbar menu).
    let onShareReady: (URL?) -> Void
    /// A single tap on the photo: toggle the shell's header
    /// chrome. (Double tap is the stage's zoom and never
    /// reaches this.)
    let onToggleChrome: () -> Void
    /// Mode changes, reported to the shell: it fades the
    /// header out while the record is up.
    let onModeChange: (Bool) -> Void
    /// The live backdrop drag factor, reported to the
    /// shell so the backdrop behind the pager fades at
    /// the same rate as this page's own.
    let onDragFadeChange: (Double) -> Void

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
    /// The drag factor frozen at the release that started
    /// the exit flight, so the flight's backdrop starts
    /// where the finger left it instead of snapping back
    /// to full black for its first frames.
    @State private var frozenDragFade: Double = 1

    /// The backdrop's drag factor (Jared, 2026-12-20):
    /// pulling DOWN - the close direction - fades the
    /// black at a unified rate with the drag, gone at
    /// 300pt of pull, so the gallery shows through as the
    /// print is pulled away. Up, toward the record, never
    /// fades it. Released short of the threshold, the drag
    /// springs back and the factor returns with it.
    private func dragFade(forHeight height: CGFloat) -> Double {
        1 - min(max(0, height) / 300, 1)
    }

    private var liveDragFade: Double {
        dragFade(forHeight: dragTranslation.height)
    }

    /// This page's backdrop opacity: the flight fade when
    /// the hero is in the air, the drag fade under the
    /// finger, the two multiplied so a dragged release
    /// hands its fade to the flight without a snap.
    private var backdropOpacity: Double {
        (heroFlying ? Double(heroProgress) : 1)
            * (heroFlying ? frozenDragFade : liveDragFade)
    }

    /// Bumped on every entry into DETAILS so the scroll view
    /// is reborn at the top.
    @State private var detailsSession = 0
    /// How far the details scroll has scrolled (points, >= 0);
    /// the stage header follows it up and out.
    @State private var detailsScrollOffset: CGFloat = 0
    /// The stage's camera, reported by FilmStageView: the
    /// grain cloud embedded over the stage is driven by these
    /// exact numbers, so zooming crosses into the cloud with
    /// the framing locked 1:1.
    @State private var stageMagnification: Double = 1
    @State private var stageFocus = CGPoint(x: 0.5, y: 0.5)
    /// This shot's grain cloud, background-prepared when the
    /// page opens; nil until ready - and until then the stage
    /// simply zooms the print, however deep the pinch goes.
    @State private var cloudModel: GrainCloudModel?

    @State private var showDeleteConfirmation = false
    @State private var redevelopedNotice = false
    @State private var shareZipURL: URL?
    /// Camera data read out of the shot's own files (the
    /// negative's EXIF plus the print's facts), loaded below.
    @State private var captureInfo: CaptureInfo?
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
        .background(Color.black.opacity(backdropOpacity))
        .onChange(of: dragTranslation) { _, newValue in
            // The shell's backdrop fades with this page's
            // drag - but not once the hero is flying: by
            // then the frozen release value is the truth,
            // and the drag state's reset must not report
            // the fade back to full.
            if isSelected && !heroFlying {
                onDragFadeChange(dragFade(forHeight: newValue.height))
            }
        }
        .task(id: shotID) {
            // The share zip is page-level work, but it must
            // never sit on the open. It used to build right
            // here, synchronously, the moment the page
            // appeared - several full-size JPEG encodes on the
            // main actor, eating the hero flight's frames and
            // delaying everything else in the viewer. Now it
            // waits for the open to settle, builds at utility
            // priority off the main actor, and reuses the zip
            // already on disk when the print has not changed.
            // The capture-data read rides this task rather
            // than one of its own on the details section:
            // the section's task never landed on device -
            // through three builds the table AND its empty
            // placeholder both stayed missing - while this
            // task demonstrably runs (it builds the share
            // zip). The read is header-only and fills the
            // state the record's camera section renders.
            if let shot {
                // self.store, explicitly: the share work
                // below declares a local `let store` later
                // in this same closure, which shadows the
                // property for the whole scope - a bare
                // `store` here reads as a capture of that
                // not-yet-declared local and does not
                // compile (Jared's build, 2026-12-20).
                let negativeURLs = [shot.dngFilename, shot.normalPhotoFilename,
                                    shot.companionFilename]
                    .compactMap { $0 }
                    .map { self.store.url(for: $0) }
                let printURL = shot.developedFilename.flatMap { self.store.url(for: $0) }
                let dngURL = shot.dngFilename.flatMap { self.store.url(for: $0) }
                let captureRecord = shot.captureInfo
                captureInfo = await Task.detached(priority: .utility) {
                    Self.readCaptureInfo(negativeURLs: negativeURLs,
                                         printURL: printURL,
                                         dngURL: dngURL,
                                         negativeIsRAW: shot.negativeIsRAW,
                                         hasHDR: shot.developedHDRFilename != nil,
                                         captureRecord: captureRecord)
                }.value
                AppLogger.shared.log(.info, "Viewer",
                    "captureInfo: \(captureInfo?.debugSummary ?? "nil")")
            }
            shareZipURL = nil
            onShareReady(nil)
            guard let shot, case .developed = shot.state else { return }
            let store = self.store
            try? await Task.sleep(for: .milliseconds(700))
            if Task.isCancelled { return }
            let url = await Task.detached(priority: .utility) {
                Self.buildShareZip(for: shot, store: store)
            }.value
            if Task.isCancelled { return }
            shareZipURL = url
            onShareReady(url)
        }
        .task(id: shotID) {
            if let shot, let aspect = fileAspect(displayURL(for: shot)) {
                headerAspect = aspect
            }
        }
        .task(id: shotID) {
            if isSelected { startCloudPrep() }
        }
        .onChange(of: isSelected) { _, selected in
            if selected { startCloudPrep() }
        }
        .onAppear { applyOrientation() }
        .onChange(of: isSelected) { _, _ in applyOrientation() }
        .onChange(of: mode) { _, _ in applyOrientation() }
    }

    /// Start (or join) this shot's background grain-cloud
    /// preparation and hold the model when it lands. Called
    /// when the page opens and when it becomes the selected
    /// page; the build itself runs detached at utility
    /// priority inside GrainCloudPreparer, so nothing here
    /// can slow the open or the zoom.
    private func startCloudPrep() {
        guard cloudModel == nil, let shot, case .developed = shot.state,
              let developed = shot.developedFilename else { return }
        let url = store.url(for: developed)
        let seed = shot.seed
        let stock = shot.effectiveStock
        Task {
            cloudModel = await GrainCloudPreparer.model(
                imageURL: url, seed: seed, stock: stock)
        }
    }

    /// The stage's magnification, formatted like the
    /// full-screen cloud's HUD (x7.5, x42, x1.2k).
    private var magnificationText: String {
        if stageMagnification < 10 { return String(format: "×%.1f", stageMagnification) }
        if stageMagnification < 1000 { return String(format: "×%.0f", stageMagnification) }
        return String(format: "×%.1fk", stageMagnification / 1000)
    }

    /// The floating depth readout shown while zoomed.
    private var magnificationPill: some View {
        Text(magnificationText)
            .font(.caption.monospacedDigit().weight(.semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Color.black.opacity(0.45), in: Capsule())
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            .padding(.bottom, 26)
            .allowsHitTesting(false)
    }

    /// How far the embedded grain cloud has taken over from
    /// the stage's print: a smoothstep across the first
    /// stretch of pinch (x1.15 to x1.6), and only once the
    /// cloud is prepared - until then the stage zooms the
    /// print alone.
    private var cloudOpacity: Double {
        guard cloudModel != nil else { return 0 }
        let t = min(max((stageMagnification - 1.15) / 0.45, 0), 1)
        return t * t * (3 - 2 * t)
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
        if newMode == .details { detailsSession += 1 }
        if newMode == .fixed { detailsScrollOffset = 0 }
        withAnimation(.spring(response: 0.42, dampingFraction: 0.95)) {
            mode = newMode
            modeProgress = newMode == .details ? 1 : 0
            dragTranslation = .zero
            // Inside the same animation, so the shell's
            // header fades on this spring, not on its own.
            onModeChange(newMode == .details)
        }
    }

    @ViewBuilder
    private func pageRoot(for shot: FilmShot) -> some View {
        GeometryReader { geo in
            ZStack(alignment: .top) {
                detailsScroll(for: shot, in: geo.size)
                stageBox(for: shot, in: geo.size)
                if mode == .fixed, stageMagnification > 1.02 {
                    magnificationPill
                }
            }
            .background(Color.black.opacity(backdropOpacity))
        }
    }

    /// The print's height at the current end of the morph: the
    /// full screen when fixed, its natural aspect-fit height
    /// (capped at 55% of the screen) as the details header.
    /// The print's height as the DETAILS header: its natural
    /// aspect-fit height, capped at 55% of the screen.
    private func headerHeight(in size: CGSize) -> CGFloat {
        min(size.width / max(headerAspect, 0.2), size.height * 0.55)
    }

    private func stageHeight(in size: CGSize) -> CGFloat {
        let header = headerHeight(in: size)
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
        // In DETAILS the header rides the scroll up and out.
        let follow = mode == .details
            ? -min(detailsScrollOffset, headerHeight(in: size)) : 0
        // The page runs short of the window's bottom edge (its
        // height is the hero flight's geometry - load-bearing,
        // do not "fix" it here). The stage's zoomed image view
        // spills into that strip because nothing clips it, but
        // the grain cloud's Metal layer is bound to its own
        // frame, so the dive stopped dead at the page's edge
        // and the flat print showed beneath it (Jared's QA
        // recording, 2026-12-19: a hard seam ~75 pt above the
        // screen's bottom, exactly at the page's edge - the
        // magnification pill's 26 pt padding measures from it).
        // The cloud alone extends to the window's bottom edge;
        // its camera keeps the stage's viewport (viewportSize),
        // so the framing stays locked 1:1. The extension fades
        // out across the details morph, where the stage is a
        // header and there is no strip to cover.
        let cloudBleed = max(0, UIScreen.main.bounds.height - size.height)
            * (1 - modeProgress)
        // Centre the print in the photo zone - since
        // 2026-12-20 the zone is the whole screen (see
        // ViewerZone): the header overlays the viewer and
        // takes no band out of it. (Before, the zone was
        // the band below the header, which left every print
        // riding high.) The whole stage
        // box (stage, cloud, state capsule) shifts together;
        // the shift fades out across the details morph,
        // where the print is a header and belongs at the top.
        // The hero's landing frame uses the same centre
        // (ViewerZone in FilmRollView.swift), so the flight
        // still lands exactly on the stage.
        let centerShift = (ViewerZone.centerY - size.height / 2)
            * (1 - modeProgress)
        ZStack(alignment: .bottom) {
            FilmStageView(url: displayURL(for: shot),
                          placeholder: heroImage,
                          dragTranslation: $dragTranslation,
                          cornerRadius: cornerRadius,
                          interactionEnabled: mode == .fixed && !heroFlying,
                          onDragEnded: handleDragEnded,
                          onZoomChange: { mag, focus in
                              stageMagnification = mag
                              stageFocus = focus
                          },
                          onPinchClose: { onExitRequested(0) },
                          maxMagnification: cloudModel != nil ? 3000 : 0,
                          isSelectedPage: isSelected,
                          sheenEnabled: paperSheen,
                          sheenAmount: paperSheenAmount,
                          onToggleChrome: onToggleChrome)
                .frame(width: size.width, height: stageHeight(in: size))
                // Never fade the stage out from under the
                // cloud: at alpha <= 0.01 UIKit hit testing
                // skips the container entirely, which killed
                // every gesture after the first zoom (round
                // 6). The cloud is opaque once faded in, so
                // the stage at full opacity beneath it is
                // never visible - it just stays touchable.
                .opacity(heroFlying ? 0 : 1)
            if let cloudModel, cloudOpacity > 0 {
                // The grain cloud, embedded: driven by the
                // stage's own camera (the same magnification
                // and focus), so the dive crosses over with
                // the framing locked 1:1. Below the grains'
                // own handoff depth the cloud renders the
                // print itself, so the crossfade is between
                // two renderings of the same image - and the
                // stage keeps every gesture throughout.
                GrainCloudEmbeddedView(model: cloudModel,
                                       focusFraction: stageFocus,
                                       magnification: stageMagnification,
                                       viewportSize: CGSize(width: size.width,
                                                            height: stageHeight(in: size)))
                    .frame(width: size.width,
                           height: stageHeight(in: size) + cloudBleed)
                    .offset(y: cloudBleed)
                    .opacity(cloudOpacity)
                    .allowsHitTesting(false)
            }
            if !isDeveloped(shot) {
                stateOverlay(for: shot)
                    .padding(.bottom, 28)
                    .opacity(heroFlying ? 0 : 1)
            }
        }
        .frame(width: size.width, height: stageHeight(in: size))
        .offset(y: yOffset + follow + centerShift)
        .scaleEffect(dragScale)
        .animation(.interactiveSpring(response: 0.3, dampingFraction: 0.95),
                   value: dragTranslation)
        // Pagination fit watch (2026-12-20): Jared reports
        // the settled photo hops up a little when paging.
        // These lines record what each page computed, so
        // the hop's source is measured, not guessed.
        .onAppear {
            AppLogger.shared.log(.info, "StageFit",
                "appear size=\(Int(size.width))x\(Int(size.height)) shift=\(String(format: "%.1f", centerShift)) stageH=\(String(format: "%.1f", stageHeight(in: size))) screen=\(Int(UIScreen.main.bounds.height)) id=\(shot.id.uuidString.prefix(8))")
        }
        .onChange(of: isSelected) { _, selected in
            if selected {
                AppLogger.shared.log(.info, "StageFit",
                    "selected size=\(Int(size.width))x\(Int(size.height)) shift=\(String(format: "%.1f", centerShift)) stageH=\(String(format: "%.1f", stageHeight(in: size))) screen=\(Int(UIScreen.main.bounds.height)) id=\(shot.id.uuidString.prefix(8))")
            }
        }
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
            if hasHero {
                // Freeze the drag's backdrop fade at the
                // release value and hand it to the shell
                // before the handoff: the flight's backdrop
                // starts there, not at full black.
                frozenDragFade = dragFade(forHeight: translation.height)
                if isSelected { onDragFadeChange(frozenDragFade) }
                // Hand the release height to the roll: its
                // flight home starts where the print was let
                // go. The stage hides as the flight begins.
                dragTranslation = .zero
                onExitRequested(translation.height)
            } else {
                // The original's fling: keep travelling with the
                // flick's momentum, then close.
                withAnimation(.easeOut(duration: 0.2)) {
                    dragTranslation.height += max(200, vY * 0.15)
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                    onExitRequested(0)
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

    /// The details scroll: full-page, under the stage, from
    /// the start. The column is padded down by however tall
    /// the stage currently is, so during the morph it rises
    /// with the shrinking print, and in DETAILS the stage -
    /// riding the scroll's offset - scrolls up and out over
    /// the padding exactly as if it were the scroll's own
    /// first element. Scrolling back to the top and pulling a
    /// little further (on the content, or on the photo
    /// itself: the stage is touch-transparent in DETAILS)
    /// hands the page back to FIXED.
    @ViewBuilder
    private func detailsScroll(for shot: FilmShot, in size: CGSize) -> some View {
        ScrollView(.vertical, showsIndicators: false) {
            detailsColumn(for: shot)
                .padding(16)
                .padding(.top, stageHeight(in: size))
                .frame(width: size.width)
        }
        .frame(width: size.width, height: size.height)
        .id(detailsSession)
        .opacity(modeProgress)
        .allowsHitTesting(mode == .details)
        .onScrollGeometryChange(for: CGFloat.self) { geo in
            geo.contentOffset.y + geo.contentInsets.top
        } action: { _, offset in
            detailsScrollOffset = max(0, offset)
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

            cameraDataSection(for: shot)

            stagesSection(for: shot)


            if case .developed = shot.state, showLabControls {
                // Closed by default; the Re-develop button in the
                // action stack below opens this panel. Running it
                // closes the viewer back to the roll.
                LabControlsView(shot: shot) {
                    onExitRequested(0)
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

    /// Capture info as a presentation table, modelled on
    /// the Photos info panel (Jared, 2026-12-20, with his
    /// screenshot of it): the camera and format up top, the
    /// lens line, the print's size line, then the exposure
    /// strip - ISO, focal length, exposure bias, aperture,
    /// shutter - with the remaining capture facts as rows
    /// beneath. Sources, in order: the negative files' EXIF
    /// (the ProRAW DNG first, then Apple's rendering, then
    /// the companion - the first that actually READS wins,
    /// not just the first that exists), the print file's
    /// dimensions and size, and finally the shot's own
    /// capture record in its diagnostics, which carries the
    /// device, ISO and shutter the camera reported at the
    /// moment of capture. Absent data is simply left out.
    private struct CaptureInfo {
        var cameraModel: String? = nil
        var formatBadge: String? = nil
        var lensLine: String? = nil
        var sizeLine: String? = nil
        var hasHDR = false
        var strip: [String] = []
        var rows: [(label: String, value: String)] = []
        var debugSummary = ""
    }

    private func cameraDataSection(for shot: FilmShot) -> some View {
        Group {
            if let captureInfo {
                if captureInfo.cameraModel != nil || !captureInfo.strip.isEmpty || !captureInfo.rows.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    if let model = captureInfo.cameraModel {
                        HStack(alignment: .firstTextBaseline) {
                            Text(model)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.white)
                            Spacer(minLength: 12)
                            if let badge = captureInfo.formatBadge {
                                Text(badge)
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.white.opacity(0.75))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color.white.opacity(0.12))
                                    .clipShape(RoundedRectangle(cornerRadius: 4))
                            }
                        }
                    }
                    if let lensLine = captureInfo.lensLine {
                        Text(lensLine)
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.6))
                    }
                    if let sizeLine = captureInfo.sizeLine {
                        HStack(alignment: .firstTextBaseline) {
                            Text(sizeLine)
                                .font(.caption)
                                .foregroundStyle(.white.opacity(0.6))
                            Spacer(minLength: 12)
                            if captureInfo.hasHDR {
                                Text("HDR")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.white.opacity(0.75))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .overlay(RoundedRectangle(cornerRadius: 8)
                                        .stroke(Color.white.opacity(0.35), lineWidth: 1))
                            }
                        }
                    }
                    if !captureInfo.strip.isEmpty {
                        Divider().overlay(Color.white.opacity(0.12))
                        HStack(spacing: 0) {
                            ForEach(Array(captureInfo.strip.enumerated()), id: \.offset) { index, item in
                                if index > 0 {
                                    Divider()
                                        .overlay(Color.white.opacity(0.12))
                                        .frame(height: 14)
                                }
                                Text(item)
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(.white.opacity(0.9))
                                    .frame(maxWidth: .infinity)
                            }
                        }
                    }
                    if !captureInfo.rows.isEmpty {
                        Divider().overlay(Color.white.opacity(0.12))
                        VStack(spacing: 5) {
                            ForEach(Array(captureInfo.rows.enumerated()), id: \.offset) { _, row in
                                HStack(alignment: .firstTextBaseline) {
                                    Text(row.label)
                                        .foregroundStyle(.white.opacity(0.55))
                                    Spacer(minLength: 12)
                                    Text(row.value)
                                        .foregroundStyle(.white.opacity(0.9))
                                        .multilineTextAlignment(.trailing)
                                }
                                .font(.caption)
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(Color.white.opacity(0.05))
                .clipShape(RoundedRectangle(cornerRadius: 12))
                } else {
                    // The read ran and found nothing at all.
                    // Shown, with what the read saw, so an
                    // empty result is distinguishable from a
                    // read that never ran - the two failures
                    // look identical from outside (2026-12-20).
                    VStack(alignment: .leading, spacing: 4) {
                        Text("No capture data found in this shot's files.")
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.55))
                        Text(captureInfo.debugSummary)
                            .font(.caption2.monospaced())
                            .foregroundStyle(.white.opacity(0.35))
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                    .background(Color.white.opacity(0.05))
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                }
            } else {
                // The read has not landed yet. Shown rather
                // than nothing: through three builds the
                // pending state rendered as an absence, so
                // "the table never appears" hid whether the
                // read was slow, stuck or never started. A
                // stuck read now says so on its face.
                HStack(spacing: 8) {
                    ProgressView()
                        .tint(.white)
                    Text("Reading capture data...")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.55))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(Color.white.opacity(0.05))
                .clipShape(RoundedRectangle(cornerRadius: 12))
            }
        }
    }

    private static func readCaptureInfo(negativeURLs: [URL], printURL: URL?,
                                        dngURL: URL?, negativeIsRAW: Bool,
                                        hasHDR: Bool, captureRecord: String?) -> CaptureInfo {
        var info = CaptureInfo()
        info.hasHDR = hasHDR
        if negativeIsRAW {
            info.formatBadge = "DNG"
        } else if let ext = printURL?.pathExtension, !ext.isEmpty {
            info.formatBadge = ext.uppercased()
        }

        func properties(of url: URL?) -> [String: Any]? {
            guard let url,
                  let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
            return CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any]
        }

        func fileSize(_ url: URL?) -> Int? {
            guard let url,
                  let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
                  let size = attrs[.size] as? Int else { return nil }
            return size
        }

        // The first negative file whose properties actually
        // read wins; a file that exists but does not parse
        // no longer ends the search (the old code picked the
        // first existing filename and stopped there).
        var sourceName = "none"
        var props: [String: Any]? = nil
        for url in negativeURLs {
            if let p = properties(of: url) {
                props = p
                sourceName = url.lastPathComponent
                break
            }
        }

        var isoText: String? = nil
        var focalText: String? = nil
        var evText: String? = nil
        var fText: String? = nil
        var shutterText: String? = nil
        var equivFocal: Int? = nil

        if let props {
            let tiff = props[kCGImagePropertyTIFFDictionary as String] as? [String: Any]
            let exif = props[kCGImagePropertyExifDictionary as String] as? [String: Any]
            info.cameraModel = tiff?[kCGImagePropertyTIFFModel as String] as? String
            let fNumber = exif?[kCGImagePropertyExifFNumber as String] as? Double
            let focal = exif?[kCGImagePropertyExifFocalLength as String] as? Double
            let equiv = exif?[kCGImagePropertyExifFocalLenIn35mmFilm as String] as? Int
            equivFocal = equiv

            if let equiv {
                let name = equiv < 18 ? "Ultra Wide Camera"
                    : equiv <= 40 ? "Wide Camera"
                    : equiv > 70 ? "Telephoto Camera" : "Camera"
                var line = "\(name) - \(equiv) mm"
                if let fNumber { line += String(format: " f/%.1f", fNumber) }
                info.lensLine = line
            } else if let focal {
                var line = String(format: "%.1f mm", focal)
                if let fNumber { line += String(format: " f/%.1f", fNumber) }
                info.lensLine = line
            }

            if let iso = (exif?[kCGImagePropertyExifISOSpeedRatings as String] as? [Int])?.first {
                isoText = "ISO \(iso)"
            }
            if let equiv {
                focalText = "\(equiv)mm"
            } else if let focal {
                focalText = String(format: "%.0fmm", focal)
            }
            if let bias = exif?[kCGImagePropertyExifExposureBiasValue as String] as? Double {
                evText = String(format: "%+.1fev", bias)
            }
            if let fNumber {
                fText = String(format: "f/%.1f", fNumber)
            }
            if let seconds = exif?[kCGImagePropertyExifExposureTime as String] as? Double {
                shutterText = stripShutterText(seconds)
            }

            if let lens = exif?[kCGImagePropertyExifLensModel as String] as? String {
                info.rows.append(("Lens", lens))
            }
            if let wb = exif?[kCGImagePropertyExifWhiteBalance as String] as? Int {
                info.rows.append(("White balance", wb == 1 ? "Manual" : "Auto"))
            }
            if let metering = exif?[kCGImagePropertyExifMeteringMode as String] as? Int {
                let names = [1: "Average", 2: "Center-weighted", 3: "Spot",
                             4: "Multi-spot", 5: "Pattern", 6: "Partial"]
                if let name = names[metering] {
                    info.rows.append(("Metering", name))
                }
            }
            if let flash = exif?[kCGImagePropertyExifFlash as String] as? Int {
                info.rows.append(("Flash", (flash & 1) == 1 ? "Fired" : "Off"))
            }
            if let w = props[kCGImagePropertyPixelWidth as String] as? Int,
               let h = props[kCGImagePropertyPixelHeight as String] as? Int {
                info.rows.append(("Negative", "\(w) × \(h)" + (negativeIsRAW ? " · DNG" : "")))
            }
        }

        // Fallback: the shot's own capture record, stored
        // on the shot at capture time (device, ISO,
        // shutter as the camera reported them). Fills only
        // what EXIF did not provide.
        func diagValue(_ key: String) -> String? {
            guard let captureRecord,
                  let range = captureRecord.range(of: key + "=") else { return nil }
            let rest = captureRecord[range.upperBound...]
            guard let first = rest.split(separator: " ").first else { return nil }
            return String(first)
        }
        if isoText == nil, let iso = diagValue("iso") {
            isoText = "ISO \(iso)"
        }
        if shutterText == nil, let dur = diagValue("expDur"),
           let seconds = Double(dur.dropLast(dur.hasSuffix("s") ? 1 : 0)) {
            shutterText = stripShutterText(seconds)
        }
        if info.lensLine == nil, let device = diagValue("device") {
            // This phone's lenses (iPhone 16 Pro): the
            // capture record names the device, the optics
            // are fixed per device.
            let lenses: [String: (name: String, mm: Int, f: Double)] = [
                "wide": ("Wide Camera", 24, 1.78),
                "tele": ("Telephoto Camera", 120, 2.8),
                "ultrawide": ("Ultra Wide Camera", 13, 2.2),
            ]
            if let lens = lenses[device] {
                info.lensLine = "\(lens.name) - \(lens.mm) mm f/\(lens.f)"
                if focalText == nil { focalText = "\(lens.mm)mm" }
                if fText == nil { fText = "f/\(lens.f)" }
            }
        }

        info.strip = [isoText, focalText, evText, fText, shutterText].compactMap { $0 }

        if let printProps = properties(of: printURL),
           let w = printProps[kCGImagePropertyPixelWidth as String] as? Int,
           let h = printProps[kCGImagePropertyPixelHeight as String] as? Int {
            var line = String(format: "%.0f MP - %d × %d", Double(w * h) / 1_000_000, w, h)
            if let size = fileSize(printURL) {
                line += " - " + ByteCountFormatter.string(fromByteCount: Int64(size),
                                                           countStyle: .file)
            }
            info.sizeLine = line
            info.rows.append(("Print", "\(w) × \(h)" + (hasHDR ? " · HDR master kept" : "")))
        }

        if let size = fileSize(dngURL) {
            info.rows.append(("Negative file", ByteCountFormatter.string(fromByteCount: Int64(size),
                                                                         countStyle: .file)))
        }
        if let size = fileSize(printURL) {
            info.rows.append(("Print file", ByteCountFormatter.string(fromByteCount: Int64(size),
                                                                      countStyle: .file)))
        }

        info.debugSummary = "source=\(sourceName) model=\(info.cameraModel != nil) "
            + "strip=\(info.strip.count) rows=\(info.rows.count) "
            + "negatives=\(negativeURLs.count) print=\(printURL != nil)"
        return info
    }

    private static func stripShutterText(_ seconds: Double) -> String {
        if seconds >= 1 { return String(format: "%.1fs", seconds) }
        if seconds <= 0 { return "-" }
        return "1/\(Int((1.0 / seconds).rounded()))s"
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
    private static func buildShareZip(for shot: FilmShot, store: FilmRollStore) -> URL? {
        // Reuse the package already on disk when the print has
        // not changed since it was built: reopening a shot is
        // not a reason to re-encode eight JPEGs.
        let zipURL = store.url(for: "InstagenFilm-shot-\(shot.id.uuidString.prefix(8)).zip")
        if let developedAt = shot.developedAt,
           let attrs = try? FileManager.default.attributesOfItem(atPath: zipURL.path),
           let builtAt = attrs[.modificationDate] as? Date,
           builtAt >= developedAt,
           (attrs[.size] as? NSNumber)?.intValue ?? 0 > 0 {
            return zipURL
        }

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

            // No Delete in this stack: deleting lives in the
            // viewer's More menu (the state rows below keep
            // their own, for throwing a shot away mid-lab).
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
/// - a pinch IN that starts at fit is a close gesture, not a
///   zoom: the print shrinks with the fingers (damped), and
///   releasing deep enough hands the page the same exit the
///   pull-down uses, so the hero flies the print home;
/// - while zoomed, the same one-finger pan moves the image
///   instead of the page;
/// - tap, press again and hold, then slide zooms one-handed:
///   up is in, down is out, measured from where the second
///   press landed, centred on the viewport, with no
///   on-screen control (Jared, 2026-12-20).
struct FilmStageView: UIViewRepresentable {
    let url: URL?
    /// Shown from the first frame while the real file decodes
    /// (the hero's image, on the viewer's initial page), so
    /// the stage is never blank under a landing flight.
    var placeholder: UIImage? = nil
    @Binding var dragTranslation: CGSize
    var cornerRadius: CGFloat = 0
    /// False in DETAILS mode: every recognizer stands down so
    /// the details scroll owns the touches, and any zoom snaps
    /// back to fit - the header print is not a zoom surface.
    var interactionEnabled: Bool = true
    var onDragEnded: (CGSize, CGSize) -> Void
    /// Reports the camera (magnification relative to fit, and
    /// the image point at the container's centre as a fraction
    /// of the image) whenever it changes, so the page can keep
    /// an embedded grain cloud's camera locked 1:1 to this one.
    var onZoomChange: ((Double, CGPoint) -> Void)? = nil
    /// A pinch-in that started at fit was released deep
    /// enough to close: the page runs its normal exit (the
    /// hero flight home when there is one).
    var onPinchClose: (() -> Void)? = nil
    /// The deepest magnification the stage may be driven to,
    /// when the host has somewhere deeper to go (the grain
    /// cloud's x3000). Zero keeps the print's own cap.
    var maxMagnification: Double = 0
    /// Whether this stage's page is the pager's selected
    /// page. Only the selected page's stage may write the
    /// pager's scroll state; neighbours stay out of it.
    var isSelectedPage: Bool = true
    /// Paper sheen preference from the Settings sheet:
    /// whether the matte-print glint layer shows at all,
    /// and how many paper grains may glint (percent of
    /// cells, the Glint amount slider).
    var sheenEnabled: Bool = true
    var sheenAmount: Double = 3.0
    /// A single tap on the photo (the shell toggles its
    /// header chrome). Wired to a recognizer that requires
    /// the double-tap zoom to fail first, so a zoom never
    /// toggles the chrome (Jared, 2026-12-19).
    var onToggleChrome: (() -> Void)? = nil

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

        // The matte-print sheen rides INSIDE the image view,
        // so every transform the stage applies - fit, pan,
        // zoom, the pinch-to-close shrink - carries it, and
        // the image view's own mask clips it to the print.
        let sheenView = PaperSheenView()
        sheenView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        imageView.addSubview(sheenView)
        coordinator.sheenView = sheenView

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

        // The tap-hold-slide zoom. The double tap and the
        // pan both wait for it to fail: a plain double tap
        // (second press released without a slide) fails it
        // and still zooms in steps, and a plain drag fails
        // it fast - the first press moving, or never
        // lifting - and still drags.
        let tapDrag = TapDragZoomGestureRecognizer(
            target: coordinator,
            action: #selector(Coordinator.handleTapDragZoom(_:)))
        tapDrag.delegate = coordinator
        view.addGestureRecognizer(tapDrag)
        coordinator.tapDragGesture = tapDrag
        doubleTap.require(toFail: tapDrag)
        pan.require(toFail: tapDrag)

        let singleTap = UITapGestureRecognizer(target: coordinator,
                                               action: #selector(Coordinator.handleSingleTap(_:)))
        singleTap.numberOfTapsRequired = 1
        singleTap.delegate = coordinator
        // The single tap fires only once a double tap has
        // failed: a zoom leaves the chrome exactly as it was.
        singleTap.require(toFail: doubleTap)
        // And for the tap-drag zoom: when it begins, the
        // double tap fails - without this, that failure
        // would release the single tap mid-slide and toggle
        // the chrome under the user's thumb.
        singleTap.require(toFail: tapDrag)
        view.addGestureRecognizer(singleTap)
        coordinator.singleTapGesture = singleTap

        return view
    }

    static func dismantleUIView(_ uiView: StageContainerView, coordinator: Coordinator) {
        coordinator.sheenView?.stopMotion()
        coordinator.endPresentationTracking()
        coordinator.releasePagerLock()
    }

    func updateUIView(_ uiView: StageContainerView, context: Context) {
        context.coordinator.parent = self
        context.coordinator.setCornerRadius(cornerRadius)
        context.coordinator.setInteractionEnabled(interactionEnabled)
        context.coordinator.load(url: url)
        context.coordinator.updateSheen()
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var parent: FilmStageView
        weak var container: StageContainerView?
        weak var imageView: UIImageView?
        weak var sheenView: PaperSheenView?
        /// The image last handed to the sheen, which keeps a
        /// small copy of its own for colour sampling.
        private var sheenFedImage: UIImage?
        weak var panGesture: UIPanGestureRecognizer?
        weak var pinchGesture: UIPinchGestureRecognizer?
        weak var doubleTapGesture: UITapGestureRecognizer?
        weak var singleTapGesture: UITapGestureRecognizer?
        weak var tapDragGesture: TapDragZoomGestureRecognizer?
        private var interactionEnabled = true
        private var loadedURL: URL?
        private var image: UIImage?
        /// Whether `image` is the full decode, or a stand-in
        /// (placeholder / downsample) still waiting for it.
        private var showingFullImage = false
        /// The last camera reported to the page, so pinch and
        /// pan event streams only report real changes.
        private var lastReportedMagnification: Double = -1
        private var lastReportedFocus = CGPoint(x: -1, y: -1)
        /// Live while a programmatic camera animation runs:
        /// reports the presentation camera every frame (see
        /// animateCamera below).
        private var cameraDisplayLink: CADisplayLink?

        // Fit + zoom state. The image view's bounds are the fit
        // size, its center carries the pan offset, and its
        // transform carries the zoom.
        private var fitSize: CGSize = .zero
        private var fitScale: CGFloat = 1
        private var zoomScale: CGFloat = 1
        private var pinchStartScale: CGFloat = 1
        /// Pinch-to-close state: whether the live pinch began
        /// at fit, and the print's visual shrink while an
        /// inward pinch is tracked. Purely visual - zoomScale
        /// (and so the reported camera) stays at fit.
        private var pinchBeganAtFit = false
        private var dismissScale: CGFloat = 1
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
            // The placeholder stands in from the first frame:
            // the flight lands on the pixels it carried, not
            // on a blank stage.
            if image == nil, let placeholder = parent.placeholder {
                image = placeholder
                imageView?.image = placeholder
                layout()
            }
            guard loadedURL != url else { return }
            loadedURL = url
            showingFullImage = false
            guard let url else { return }
            // A reopen finds the master already decoded.
            if let full = FilmFileImage.cachedFullImage(at: url) {
                showingFullImage = true
                image = full
                imageView?.image = full
                zoomScale = 1
                layout()
                return
            }
            Task.detached(priority: .userInitiated) {
                // Progressive: the shared cache's downsample
                // first (fast, and the grid keeps it warm),
                // then the full decode - whole, so an HDR
                // master keeps its gain map - which the cache
                // keeps for the next open.
                let standIn = FilmFileImage.downsampledImage(at: url, maxPixelSize: 1600)
                await MainActor.run { [weak self] in
                    guard let self, self.loadedURL == url, !self.showingFullImage,
                          let standIn else { return }
                    self.image = standIn
                    self.imageView?.image = standIn
                    self.zoomScale = 1
                    self.layout()
                }
                let full = FilmFileImage.loadFullImage(at: url)
                await MainActor.run { [weak self] in
                    guard let self, self.loadedURL == url else { return }
                    self.showingFullImage = true
                    self.image = full
                    self.imageView?.image = full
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
            // Touch transparency is not stateful like the rest:
            // in Details the container must never intercept touches
            // (pulls on the photo belong to the scroll beneath it),
            // so set it even when nothing else changes.
            container?.isUserInteractionEnabled = enabled
            guard enabled != interactionEnabled else { return }
            interactionEnabled = enabled
            if !enabled {
                clearDismiss(instant: true)
                if direction == .vertical {
                    parent.dragTranslation = .zero
                    direction = .undetermined
                }
                if isZoomed {
                    resetZoom(animated: true)
                }
            }
            panGesture?.isEnabled = enabled
            pinchGesture?.isEnabled = enabled
            doubleTapGesture?.isEnabled = enabled
            tapDragGesture?.isEnabled = enabled
            applyPagerLock()
            updateSheen()
        }

        /// The paper sheen follows the camera: full strength
        /// at fit - a print in the hand - fading out across
        /// the grain cloud's own fade-in band, because the
        /// dive trades the paper's surface for the emulsion
        /// itself. Off entirely in DETAILS, where the stage
        /// is a header, and on pages the pager has not
        /// selected. The gyro only runs while the sheen can
        /// actually be seen.
        func updateSheen(liveZoom: CGFloat? = nil) {
            guard let sheenView else { return }
            sheenView.setAmount(parent.sheenAmount)
            let t = min(max((Double(liveZoom ?? zoomScale) - 1.12) / 0.43, 0), 1)
            let fade = 1 - t * t * (3 - 2 * t)
            let visible = parent.sheenEnabled && interactionEnabled
                && parent.isSelectedPage && fade > 0.01
            sheenView.setIntensity(visible ? fade : 0)
            if visible {
                sheenView.startMotion()
            } else {
                sheenView.stopMotion()
            }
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
            if sheenFedImage !== image {
                sheenFedImage = image
                sheenView?.setImage(image)
            }
            reportZoom()
        }

        /// Report the camera to the page (see FilmStageView's
        /// onZoomChange): magnification relative to fit, and
        /// the image point under the container's centre as a
        /// fraction of the image - the same two numbers the
        /// grain cloud's camera is made of, so driving the
        /// cloud from them is a 1:1 lock, not a conversion.
        private func reportZoom() {
            guard let imageView else { return }
            reportZoom(zoom: zoomScale, center: imageView.center)
        }

        private func reportZoom(zoom: CGFloat, center: CGPoint) {
            updateSheen(liveZoom: zoom)
            guard let container,
                  fitSize.width > 0, fitSize.height > 0,
                  parent.onZoomChange != nil else { return }
            let local = CGPoint(
                x: fitSize.width / 2 + (container.bounds.midX - center.x) / zoom,
                y: fitSize.height / 2 + (container.bounds.midY - center.y) / zoom)
            let focus = CGPoint(x: local.x / fitSize.width,
                                y: local.y / fitSize.height)
            let mag = Double(zoom)
            guard abs(mag - lastReportedMagnification) > 0.0005
                    || abs(focus.x - lastReportedFocus.x) > 0.0005
                    || abs(focus.y - lastReportedFocus.y) > 0.0005 else { return }
            lastReportedMagnification = mag
            lastReportedFocus = focus
            parent.onZoomChange?(mag, focus)
        }

        // MARK: Animated-camera tracking

        /// Programmatic zooms (double-tap in, double-tap out,
        /// the pan/pinch release clamps) animate the image
        /// view's transform and centre on the presentation
        /// layer, while the model values - and the one
        /// reportZoom they fire - jump straight to the
        /// destination. The grain cloud, driven by the
        /// reports, landed at the destination instantly and
        /// sat there, separated from the still-travelling
        /// print, for the whole bounce - and differently in
        /// each direction, because zooming in crossfades the
        /// cloud in over the transit while zooming out
        /// removes it at the first frame. Every programmatic
        /// camera animation now runs through here, and while
        /// it runs a display link reports the PRESENTATION
        /// camera every frame, so the cloud rides the same
        /// spring as the print, in both directions.
        private func animateCamera(duration: TimeInterval, damping: CGFloat,
                                   _ animations: @escaping () -> Void) {
            beginPresentationTracking()
            UIView.animate(withDuration: duration, delay: 0,
                           usingSpringWithDamping: damping,
                           initialSpringVelocity: 0,
                           animations: animations) { [weak self] _ in
                self?.endPresentationTracking()
                self?.reportZoom()
            }
        }

        private func beginPresentationTracking() {
            guard cameraDisplayLink == nil else { return }
            let link = CADisplayLink(target: self,
                                     selector: #selector(presentationTick))
            link.add(to: .main, forMode: .common)
            cameraDisplayLink = link
        }

        fileprivate func endPresentationTracking() {
            cameraDisplayLink?.invalidate()
            cameraDisplayLink = nil
        }

        @objc private func presentationTick() {
            guard let imageView,
                  let presentation = imageView.layer.presentation() else { return }
            let t = presentation.transform
            let zoom = CGFloat(sqrt(Double(t.m11 * t.m11 + t.m12 * t.m12)))
            guard zoom > 0.001 else { return }
            reportZoom(zoom: zoom, center: presentation.position)
        }

        // MARK: Zoom geometry

        private var maxZoom: CGFloat {
            // With a grain cloud ready, the dive may run to
            // the cloud's own depth; the print alone caps at
            // about 12 screen points per print pixel.
            if parent.maxMagnification > 0 { return CGFloat(parent.maxMagnification) }
            return max(2, 12 / max(fitScale, 0.001))
        }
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
            reportZoom()
            applyPagerLock()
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
                animateCamera(duration: 0.3, damping: 0.85) {
                    imageView.center = center
                }
            } else {
                imageView.center = center
            }
            reportZoom()
        }

        /// The pinch-to-close shrink, applied like a zoom but
        /// tracked apart from zoomScale: anchored at the pinch
        /// centroid, gone when the gesture resolves.
        private func setDismissScale(_ newScale: CGFloat, anchoredAt centroid: CGPoint) {
            guard let imageView else { return }
            let center = imageView.center
            let v = CGPoint(x: (centroid.x - center.x) / max(dismissScale, 0.001),
                            y: (centroid.y - center.y) / max(dismissScale, 0.001))
            dismissScale = newScale
            imageView.transform = CGAffineTransform(scaleX: newScale, y: newScale)
            imageView.center = CGPoint(x: centroid.x - v.x * newScale,
                                       y: centroid.y - v.y * newScale)
        }

        /// End the shrink: instantly when the hero is taking
        /// over (it presents the print at fit, so the snap
        /// happens underneath it), on a spring when the pinch
        /// fell short and the print settles back to fit.
        private func clearDismiss(instant: Bool) {
            guard let container, let imageView else {
                dismissScale = 1
                return
            }
            dismissScale = 1
            let mid = CGPoint(x: container.bounds.midX, y: container.bounds.midY)
            if instant {
                imageView.transform = .identity
                imageView.center = mid
            } else {
                UIView.animate(withDuration: 0.35, delay: 0,
                               usingSpringWithDamping: 0.8,
                               initialSpringVelocity: 0) {
                    imageView.transform = .identity
                    imageView.center = mid
                }
            }
        }

        private func resetZoom(animated: Bool) {
            guard let container, let imageView else { return }
            zoomScale = 1
            let mid = CGPoint(x: container.bounds.midX, y: container.bounds.midY)
            if animated {
                animateCamera(duration: 0.35, damping: 0.8) {
                    imageView.transform = .identity
                    imageView.center = mid
                }
            } else {
                imageView.transform = .identity
                imageView.center = mid
            }
            reportZoom()
            applyPagerLock()
        }

        // MARK: Pager lock

        /// The pager's scroll view, found by fingerprint: the
        /// ancestor scroll view with paging enabled. (First
        /// match by type alone is how the old PagerLock could
        /// spend its writes on the wrong scroll view; the
        /// details scroll is a sibling subtree, never an
        /// ancestor, and nothing else above the stage pages.)
        private func findPagerScrollView() -> UIScrollView? {
            var current = container?.superview
            while let view = current {
                if let scroll = view as? UIScrollView, scroll.isPagingEnabled {
                    return scroll
                }
                current = view.superview
            }
            return nil
        }

        /// Whether this coordinator currently holds the pager
        /// lock (the state below), tracked so the flag is
        /// written on changes only - and logged, so a test's
        /// console shows the lock engaging.
        private var pagerLocked = false

        /// A pinch between .began and .ended: part of the lock
        /// state, so the pager is held from the pinch's first
        /// frame, before the zoom crosses the zoomed line.
        private var pinchInFlight = false

        /// The stage owns the pager's scroll state while its
        /// page is selected: locked whenever the stage is
        /// zoomed (a horizontal drag then pans the image,
        /// never turns the page), inert (DETAILS, hero
        /// flight), mid-pinch, or mid vertical page-drag;
        /// unlocked at fit with nothing in flight. Every lock
        /// write in the stage goes through here - the
        /// transient lock/unlock calls the gesture handlers
        /// used to make are gone (round 10): the pinch-end
        /// one released the pager the moment a zoom landed,
        /// while this state still believed it held the lock,
        /// so the next drag paged.
        private func applyPagerLock() {
            guard parent.isSelectedPage else { return }
            let want = isZoomed || !interactionEnabled
                || pinchInFlight || tapDragInFlight || direction == .vertical
            guard want != pagerLocked else { return }
            pagerLocked = want
            if pagerScrollView == nil {
                pagerScrollView = findPagerScrollView()
            }
            pagerScrollView?.isScrollEnabled = !want
            AppLogger.shared.log(.info, "Pager",
                "locked=\(want) zoomed=\(isZoomed) interaction=\(interactionEnabled) pagerFound=\(pagerScrollView != nil)")
        }

        /// The stage is going away: hand the pager back.
        func releasePagerLock() {
            guard parent.isSelectedPage, pagerLocked else { return }
            pagerLocked = false
            pagerScrollView?.isScrollEnabled = true
        }

        // MARK: Gestures

        @objc func handlePan(_ gesture: UIPanGestureRecognizer) {
            guard let view = gesture.view else { return }
            let translation = gesture.translation(in: view)
            let velocity = gesture.velocity(in: view)

            switch gesture.state {
            case .began:
                // A live gesture takes the camera: any
                // programmatic animation still in flight is
                // superseded (its presentation reports would
                // fight the gesture's own).
                endPresentationTracking()
                panStartCenter = imageView?.center ?? .zero
                direction = .undetermined
                didHaptic = false
            case .changed:
                if isZoomed {
                    // Pan the image, not the page - and report
                    // the camera as it moves, so an embedded
                    // grain cloud pans WITH the drag instead
                    // of jumping to it at release.
                    imageView?.center = CGPoint(x: panStartCenter.x + translation.x,
                                                y: panStartCenter.y + translation.y)
                    reportZoom()
                    return
                }
                if direction == .undetermined {
                    let absX = abs(translation.x)
                    let absY = abs(translation.y)
                    if absX > 10 || absY > 10 {
                        if absY / (absX + absY) > 0.6 {
                            direction = .vertical
                            applyPagerLock()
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
                direction = .undetermined
                applyPagerLock()
            default:
                break
            }
        }

        @objc func handlePinch(_ gesture: UIPinchGestureRecognizer) {
            guard let view = gesture.view else { return }
            switch gesture.state {
            case .began:
                endPresentationTracking()
                pinchStartScale = zoomScale
                pinchBeganAtFit = zoomScale <= 1.001
                dismissScale = 1
                // A pinch supersedes any mode drag in flight.
                if direction == .vertical {
                    parent.dragTranslation = .zero
                    direction = .undetermined
                }
                pinchInFlight = true
                applyPagerLock()
            case .changed:
                if pinchBeganAtFit, gesture.scale < 1 {
                    // Pinched in from fit: a close gesture, not
                    // a zoom. The print shrinks with the fingers
                    // (damped, the way Photos does it) and the
                    // camera never moves - zoomScale stays 1.
                    if zoomScale > 1 { resetZoom(animated: false) }
                    let visual = max(1 - (1 - gesture.scale) * 0.65, 0.45)
                    setDismissScale(visual, anchoredAt: gesture.location(in: view))
                } else {
                    if dismissScale < 1 { clearDismiss(instant: true) }
                    setZoom(pinchStartScale * gesture.scale,
                            anchoredAt: gesture.location(in: view))
                }
            case .ended, .cancelled, .failed:
                pinchInFlight = false
                if dismissScale < 1 {
                    // Released from a pinch-in at fit: deep
                    // enough flies home through the same exit
                    // the pull-down uses (the stage snaps back
                    // to fit under the hero as it takes over);
                    // short of that, the print springs back. A
                    // cancelled pinch - DETAILS standing the
                    // stage down mid-gesture - never closes.
                    let shouldClose = pinchBeganAtFit && interactionEnabled
                        && gesture.state == .ended && gesture.scale < 0.75
                    clearDismiss(instant: shouldClose)
                    if shouldClose {
                        let generator = UIImpactFeedbackGenerator(style: .light)
                        generator.impactOccurred()
                        parent.onPinchClose?()
                    }
                } else if zoomScale <= 1.02 {
                    resetZoom(animated: true)
                } else {
                    clampCenter(animated: true)
                }
                pinchBeganAtFit = false
                applyPagerLock()
            default:
                break
            }
        }

        /// Whether a tap-drag zoom is between its slide
        /// start and its release: part of the pager lock
        /// state, like pinchInFlight, so the pager is held
        /// from the slide's first frame.
        private var tapDragInFlight = false
        private var tapDragStartScale: CGFloat = 1

        @objc func handleTapDragZoom(_ gesture: TapDragZoomGestureRecognizer) {
            guard let view = gesture.view else { return }
            switch gesture.state {
            case .began:
                endPresentationTracking()
                tapDragStartScale = zoomScale
                if dismissScale < 1 { clearDismiss(instant: true) }
                tapDragInFlight = true
                applyPagerLock()
            case .changed:
                // Up is in, down is out, measured from
                // where the second press landed - sliding
                // back to that point returns to the zoom
                // the gesture started at. Exponential, a
                // doubling per 140 points, so the whole
                // range stays reachable in a thumb's travel.
                // Centred on the viewport, not the touch
                // (Jared, 2026-12-20).
                let dy = gesture.startLocation.y - gesture.currentLocation.y
                let target = tapDragStartScale * pow(2, dy / 140)
                setZoom(target, anchoredAt: CGPoint(x: view.bounds.midX,
                                                    y: view.bounds.midY))
            case .ended, .cancelled, .failed:
                tapDragInFlight = false
                if zoomScale <= 1.02 {
                    resetZoom(animated: true)
                } else {
                    clampCenter(animated: true)
                }
                applyPagerLock()
            default:
                break
            }
        }

        @objc func handleSingleTap(_ gesture: UITapGestureRecognizer) {
            // Only in the fixed photo mode: in DETAILS the
            // stage stands down and taps belong to the scroll.
            guard interactionEnabled else { return }
            parent.onToggleChrome?()
        }

        @objc func handleDoubleTap(_ gesture: UITapGestureRecognizer) {
            guard let view = gesture.view else { return }
            let point = gesture.location(in: view)
            if isZoomed {
                resetZoom(animated: true)
            } else {
                animateCamera(duration: 0.35, damping: 0.8) { [weak self] in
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
            // The tap-drag zoom owns its touches outright
            // (the pan and the taps already wait on its
            // failure through require(toFail:)).
            if gestureRecognizer is TapDragZoomGestureRecognizer
                || other is TapDragZoomGestureRecognizer {
                return false
            }
            if direction == .vertical { return false }
            return true
        }
    }
}

/// Tap, then press again and hold, then slide: the second
/// press's landing point is the zero, sliding up zooms in
/// and sliding down zooms out - a one-thumb zoom with no
/// on-screen control (Jared, 2026-12-20). The recognizer
/// stays possible until the second press actually slides,
/// so a plain double tap fails it (the second press lifts
/// without sliding) and reaches the double-tap recognizer,
/// and a plain drag fails it fast (the first press moves,
/// or is held past a tap's length) and reaches the pan.
final class TapDragZoomGestureRecognizer: UIGestureRecognizer {
    /// Where the second press landed - the gesture's zero.
    private(set) var startLocation: CGPoint = .zero
    /// The second press's current point.
    private(set) var currentLocation: CGPoint = .zero

    private enum Phase { case idle, firstDown, awaitingSecond, secondDown, sliding }
    private var phase: Phase = .idle
    private var firstLocation: CGPoint = .zero
    private var firstUpTime: TimeInterval = 0
    private var timer: DispatchWorkItem?

    private func cancelTimer() {
        timer?.cancel()
        timer = nil
    }

    private func armTimer(_ delay: TimeInterval, _ fire: @escaping () -> Void) {
        cancelTimer()
        let item = DispatchWorkItem { fire() }
        timer = item
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesBegan(touches, with: event)
        guard let view else { return }
        if touches.count > 1 || (event.allTouches?.count ?? 0) > 1 {
            // A second finger is pinch territory.
            if phase == .sliding {
                state = .cancelled
            } else if phase != .idle {
                phase = .idle
                state = .failed
            }
            return
        }
        guard let touch = touches.first else { return }
        let point = touch.location(in: view)
        switch phase {
        case .idle:
            phase = .firstDown
            firstLocation = point
            // A press that never lifts is not a tap: fail,
            // so a hold-then-drag is not held up by us.
            armTimer(0.3) { [weak self] in
                guard let self, self.phase == .firstDown else { return }
                self.phase = .idle
                self.state = .failed
            }
        case .awaitingSecond:
            cancelTimer()
            let near = hypot(point.x - firstLocation.x,
                             point.y - firstLocation.y) <= 60
            if event.timestamp - firstUpTime <= 0.4, near {
                phase = .secondDown
                startLocation = point
                currentLocation = point
            } else {
                phase = .idle
                state = .failed
            }
        default:
            break
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesMoved(touches, with: event)
        guard let view, let touch = touches.first else { return }
        let point = touch.location(in: view)
        switch phase {
        case .firstDown:
            if hypot(point.x - firstLocation.x,
                     point.y - firstLocation.y) > 12 {
                cancelTimer()
                phase = .idle
                state = .failed
            }
        case .secondDown:
            currentLocation = point
            if hypot(point.x - startLocation.x,
                     point.y - startLocation.y) > 8 {
                phase = .sliding
                state = .began
            }
        case .sliding:
            currentLocation = point
            state = .changed
        default:
            break
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesEnded(touches, with: event)
        switch phase {
        case .firstDown:
            cancelTimer()
            phase = .awaitingSecond
            firstUpTime = event.timestamp
            armTimer(0.4) { [weak self] in
                guard let self, self.phase == .awaitingSecond else { return }
                self.phase = .idle
                self.state = .failed
            }
        case .secondDown:
            // A clean second tap: fail, so the double-tap
            // recognizer can have it.
            phase = .idle
            state = .failed
        case .sliding:
            phase = .idle
            state = .ended
        default:
            break
        }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesCancelled(touches, with: event)
        cancelTimer()
        if phase == .sliding {
            phase = .idle
            state = .cancelled
        } else if phase != .idle {
            phase = .idle
            state = .failed
        }
    }

    override func reset() {
        super.reset()
        cancelTimer()
        phase = .idle
    }
}

/// A plain container that reports its layout passes - rotation
/// and mode changes resize the stage without SwiftUI re-invoking
/// updateUIView for a pure frame change (the same trap
/// ZoomableImageView's bounds observation works around).
final class StageContainerView: UIView {
    var onLayout: (() -> Void)?

    override func layoutSubviews() {
        super.layoutSubviews()
        onLayout?()
    }
}

// MARK: - Paper sheen

/// Uniforms for the paper-sheen shader; must match the Metal
/// struct in sheenShaderSource field for field.
private struct SheenUniforms {
    /// Light direction in uv space (y down), ~unit length.
    var light: SIMD2<Float> = SIMD2(-0.53, -0.85)
    /// Global strength 0..1: the stage's fade (fit -> dive).
    var intensity: Float = 0
    /// View size in points - the paper-cell maths works in
    /// points, so the grain scale is physical.
    var viewSize: SIMD2<Float> = .zero
    /// Paper grain cell size in points.
    var cellSize: Float = 2.4
    /// Eligibility gate: a cell may glint only when its
    /// gate hash clears this (1 - amount/100, from the
    /// Settings Glint amount). Appended at the end; the
    /// Metal struct matches.
    var gateThreshold: Float = 0.97
}

private let sheenShaderSource = """
#include <metal_stdlib>
using namespace metal;

struct SheenUniforms {
    float2 light;
    float intensity;
    float2 viewSize;
    float cellSize;
    float gateThreshold;
};

struct SheenOut {
    float4 pos [[position]];
    float2 uv;
};

vertex SheenOut sheenVertex(uint vid [[vertex_id]]) {
    float2 corners[4] = { float2(-1.0, -1.0), float2(1.0, -1.0),
                          float2(-1.0,  1.0), float2(1.0,  1.0) };
    float2 uvs[4]     = { float2(0.0, 1.0), float2(1.0, 1.0),
                          float2(0.0, 0.0), float2(1.0, 0.0) };
    SheenOut out;
    out.pos = float4(corners[vid], 0.0, 1.0);
    out.uv = uvs[vid];
    return out;
}

static float sheenHash(float2 cell, float salt) {
    return fract(sin(dot(cell, float2(127.1, 311.7)) + salt * 74.7) * 43758.5453);
}

fragment float4 sheenFragment(SheenOut in [[stage_in]],
                              texture2d<float> photo [[texture(0)]],
                              constant SheenUniforms &u [[buffer(0)]]) {
    constexpr sampler s(mag_filter::linear, min_filter::linear);
    float3 base = photo.sample(s, in.uv).rgb;

    // Discrete microfacet glints, after the real physics
    // (Jakob et al.'s stochastic microfacet work): the
    // print's surface is a field of microscopic facets, and
    // a facet throws light into your eye only when its
    // normal bisects the light and view directions - the
    // half-vector condition. Tilting sweeps that condition
    // across the field, so individual grains arc up to one
    // peak and back down. Most cells can never glint at
    // all (the gate), and the lobe is a smooth Gaussian, so
    // the field reads as sparse, soft twinkles - not a star
    // field blinking.
    float2 p = in.uv * u.viewSize;
    float2 cellCoord = p / u.cellSize;
    float2 cell = floor(cellCoord);
    float2 f = fract(cellCoord);
    float rFacet = sheenHash(cell, 1.0);
    float rStrength = sheenHash(cell, 2.0);
    float rGate = sheenHash(cell, 5.0);
    float rWidth = sheenHash(cell, 6.0);
    float2 centre = float2(sheenHash(cell, 3.0), sheenHash(cell, 4.0)) * 0.7 + 0.15;
    float d = length((f - centre) * u.cellSize);
    float dotShape = smoothstep(0.95, 0.2, d);
    float ang = rFacet * 6.2831853;
    float2 facet = float2(cos(ang), sin(ang));
    float align = max(dot(facet, u.light), 0.0);
    float lobeWidth = 0.085 * (0.7 + 0.6 * rWidth);
    float lobe = exp(-pow((1.0 - align) / lobeWidth, 2.0));
    float eligible = step(u.gateThreshold, rGate);
    float glint = lobe * pow(rStrength, 3.0) * eligible * dotShape;

    // The broad matte wash: a whisper of light leaning in
    // from wherever the light is coming from.
    float wash = pow(0.5 + 0.5 * dot(in.uv - 0.5, u.light), 3.0) * 0.045;

    float ga = clamp(glint * 1.0, 0.0, 1.0) * u.intensity;
    float wa = wash * u.intensity;
    // A glint is a SURFACE reflection - the coating's, not
    // the dyes' - so its colour is the light's, only
    // lightly tinted by the image beneath, and its absolute
    // brightness is roughly constant across the photo. That
    // is why real print sparkle reads strongest over the
    // dark tones and disappears into the highlights: the
    // contrast does it, not the glint. (V1 multiplied the
    // photo colour up, which inverted this - brightest
    // where the photo was already bright.)
    float3 glintColor = mix(base * 1.15, float3(1.0, 0.985, 0.96), 0.8);
    // Premultiplied output (blend: one / one-minus-source-alpha).
    float3 premul = glintColor * ga + float3(1.0) * wa;
    return float4(premul, clamp(ga + wa, 0.0, 1.0));
}
"""

/// The surface of a matte print, laid over the stage's
/// print (Jared's ask, 2026-12-19): holding a printed photo,
/// individual paper grains catch the light as you tilt it.
/// This view is that surface - a sparse field of glints in
/// the photo's own colours, lit by a light that follows the
/// gyroscope, over a faint directional wash.
///
/// It lives inside the stage's image view, so it inherits
/// every transform for free, and it is deliberately cheap:
/// one small quad, a static texture sampled for colour, a
/// paused view that only redraws when the light or the
/// stage's fade actually changes, and a gyro that only runs
/// while the sheen is visible. The gallery never gets one -
/// viewer only, per the ask.
final class PaperSheenView: MTKView {
    private var pipeline: MTLRenderPipelineState?
    private var queue: MTLCommandQueue?
    private var photoTexture: MTLTexture?
    private var uniforms = SheenUniforms()
    private let motionManager = CMMotionManager()
    private var motionReference: CMAttitude?
    /// The light with no tilt yet: from the upper left, a
    /// print held under a lamp.
    private let baseLight = SIMD2<Float>(-0.53, -0.85)
    private var smoothedLight = SIMD2<Float>(-0.53, -0.85)

    init() {
        let device = MTLCreateSystemDefaultDevice()
        super.init(frame: .zero, device: device)
        isOpaque = false
        backgroundColor = .clear
        layer.isOpaque = false
        isUserInteractionEnabled = false
        framebufferOnly = true
        isPaused = true
        enableSetNeedsDisplay = true
        colorPixelFormat = .bgra8Unorm
        clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        if let device {
            queue = device.makeCommandQueue()
            pipeline = Self.makePipeline(device: device)
        }
        isHidden = true
    }

    required init(coder: NSCoder) {
        fatalError("PaperSheenView is built in code")
    }

    private static func makePipeline(device: MTLDevice) -> MTLRenderPipelineState? {
        guard let library = try? device.makeLibrary(source: sheenShaderSource, options: nil),
              let vertex = library.makeFunction(name: "sheenVertex"),
              let fragment = library.makeFunction(name: "sheenFragment")
        else { return nil }
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = vertex
        descriptor.fragmentFunction = fragment
        descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
        let attachment = descriptor.colorAttachments[0]!
        attachment.isBlendingEnabled = true
        attachment.rgbBlendOperation = .add
        attachment.alphaBlendOperation = .add
        attachment.sourceRGBBlendFactor = .one
        attachment.sourceAlphaBlendFactor = .one
        attachment.destinationRGBBlendFactor = .oneMinusSourceAlpha
        attachment.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        return try? device.makeRenderPipelineState(descriptor: descriptor)
    }

    /// Hand the sheen the print to sample colour from. It
    /// keeps a modest copy - glints only need the local
    /// colour, and the full print texture stays the stage's.
    func setImage(_ image: UIImage) {
        guard let device else { return }
        let maxEdge: CGFloat = 1200
        let longest = max(image.size.width, image.size.height)
        let scale = min(1, maxEdge / max(longest, 1))
        let target = CGSize(width: image.size.width * scale,
                            height: image.size.height * scale)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let small = UIGraphicsImageRenderer(size: target, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: target))
        }
        guard let cgImage = small.cgImage else { return }
        let loader = MTKTextureLoader(device: device)
        photoTexture = try? loader.newTexture(cgImage: cgImage,
                                              options: [.SRGB: false as NSNumber])
        setNeedsDisplay()
    }

    /// How many paper grains may glint, as a percentage of
    /// cells (Settings > Paper sheen > Glint amount).
    func setAmount(_ percent: Double) {
        let threshold = Float(1 - min(max(percent, 0), 20) / 100)
        if abs(threshold - uniforms.gateThreshold) > 0.0005 {
            uniforms.gateThreshold = threshold
            setNeedsDisplay()
        }
    }

    /// The stage's fade, 0..1. Changes below the visible
    /// threshold do not cost a redraw.
    func setIntensity(_ value: Double) {
        let clamped = Float(min(max(value, 0), 1))
        if abs(clamped - uniforms.intensity) > 0.004 {
            uniforms.intensity = clamped
            setNeedsDisplay()
        }
        isHidden = clamped <= 0.004 || pipeline == nil
    }

    func startMotion() {
        guard pipeline != nil, motionManager.isDeviceMotionAvailable,
              !motionManager.isDeviceMotionActive else { return }
        motionReference = nil
        motionManager.deviceMotionUpdateInterval = 1.0 / 30.0
        motionManager.startDeviceMotionUpdates(to: .main) { [weak self] motion, _ in
            guard let self, let motion else { return }
            guard let reference = self.motionReference else {
                self.motionReference = motion.attitude
                return
            }
            // Tilt relative to the pose the viewer opened in.
            // Roll swings the light sideways; pitch (top of
            // the phone tipping away) lifts it - the signs
            // are the first thing to flip if a device test
            // says the light moves the wrong way.
            let dRoll = Float(motion.attitude.roll - reference.roll)
            let dPitch = Float(motion.attitude.pitch - reference.pitch)
            var target = self.baseLight + SIMD2(dRoll, -dPitch) * 1.6
            let length = sqrt(target.x * target.x + target.y * target.y)
            if length > 0.001 { target /= length }
            self.smoothedLight += (target - self.smoothedLight) * 0.25
            let dx = self.smoothedLight.x - self.uniforms.light.x
            let dy = self.smoothedLight.y - self.uniforms.light.y
            if dx * dx + dy * dy > 0.000004 {
                self.uniforms.light = self.smoothedLight
                self.setNeedsDisplay()
            }
        }
    }

    func stopMotion() {
        if motionManager.isDeviceMotionActive {
            motionManager.stopDeviceMotionUpdates()
        }
        motionReference = nil
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { stopMotion() }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        setNeedsDisplay()
    }

    override func draw(_ rect: CGRect) {
        guard let pipeline, let queue, let photoTexture,
              let drawable = currentDrawable,
              let pass = currentRenderPassDescriptor,
              let buffer = queue.makeCommandBuffer(),
              let encoder = buffer.makeRenderCommandEncoder(descriptor: pass)
        else { return }
        uniforms.viewSize = SIMD2(Float(bounds.width), Float(bounds.height))
        var current = uniforms
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentTexture(photoTexture, index: 0)
        encoder.setFragmentBytes(&current,
                                 length: MemoryLayout<SheenUniforms>.stride,
                                 index: 0)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        encoder.endEncoding()
        buffer.present(drawable)
        buffer.commit()
    }
}
