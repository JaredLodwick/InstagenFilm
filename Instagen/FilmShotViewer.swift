//
//  FilmShotViewer.swift
//  InstagenFilm
//
//  The full-page shot viewer, restored 2026-12-17 from the
//  original Instagen app's MediaViewer design (see
//  src/Instagen/MediaViewer.swift - 3,331 lines, deleted in the
//  fork surgery, REMOVALS.md §2) at Jared's direction. The old
//  roll detail was a sheet with its own chrome; he could tell it
//  was not his viewer. This shell follows the original: a
//  full-screen cover instead of a sheet (the camera session
//  stops while the roll is up - see CameraPreview), an X close
//  button top-left, a centered date pill, an ellipsis menu
//  top-right (Share / Delete), and paging across the roll's
//  shots in a page-style TabView.
//
//  Each page follows the iOS Photos arrangement from Jared's
//  reference video: the print sits centered, vertically and
//  horizontally, in a stage exactly one screen tall, and the
//  record (title/date/stock), the Stages card, Diagnostics, Lab
//  Controls and the action stack all live below the fold -
//  scroll the photo up to reach them. The per-shot sections are
//  the fork's own (Stages grid, Lab Controls, share zip),
//  carried over from the retired sheet detail view with their
//  behavior unchanged.
//

import SwiftUI
import UIKit

struct FilmShotViewer: View {
    /// The roll's shots in grid order, snapshotted as the viewer
    /// opens; pages resolve their shots live from the store.
    let shotIDs: [UUID]
    let initialShotID: UUID

    @EnvironmentObject private var store: FilmRollStore
    @Environment(\.dismiss) private var dismiss

    @State private var orderedIDs: [UUID]
    @State private var selectedID: UUID
    /// Share zips reported up by each page as it builds them,
    /// keyed by shot, for the toolbar menu's Share item.
    @State private var shareURLs: [UUID: URL] = [:]
    @State private var showDeleteConfirm = false

    init(shotIDs: [UUID], initialShotID: UUID) {
        self.shotIDs = shotIDs
        self.initialShotID = initialShotID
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
                        onClose: { dismiss() },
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
                        dismiss()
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
        // The viewer is the one place the app may rotate (as it
        // was in the sheet detail it replaces).
        .onAppear { OrientationGate.set(.allButUpsideDown) }
        .onDisappear { OrientationGate.set(.portrait) }
    }

    /// After a deletion, land on a neighbouring page; close the
    /// viewer when nothing is left.
    private func handleDeleted(_ id: UUID) {
        guard let index = orderedIDs.firstIndex(of: id) else { return }
        orderedIDs.remove(at: index)
        shareURLs[id] = nil
        if orderedIDs.isEmpty {
            dismiss()
        } else if selectedID == id {
            selectedID = orderedIDs[min(index, orderedIDs.count - 1)]
        }
    }
}

/// One page of the viewer: a single shot. The photo stage fills
/// the first screen; everything else is below the fold in the
/// same scroll. Presentation, chrome and paging live in
/// FilmShotViewer; the page reports its share zip up and asks
/// the shell to close or step aside when it is deleted.
private struct FilmShotPage: View {
    let shotID: UUID
    /// Close the viewer (back to the roll) - used after a
    /// re-develop run starts.
    let onClose: () -> Void
    /// This shot was deleted from inside the page.
    let onDeleted: () -> Void
    /// The page's share zip is ready (for the toolbar menu).
    let onShareReady: (URL?) -> Void

    @EnvironmentObject private var store: FilmRollStore
    @EnvironmentObject private var lab: DevelopmentQueue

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
                pageContent(for: shot)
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
    }

    @ViewBuilder
    private func pageContent(for shot: FilmShot) -> some View {
        ScrollView {
            VStack(spacing: 0) {
                // The photo stage: exactly one screen tall, the
                // print centered in it vertically and horizontally
                // (ZoomableImageView fits and centers inside its
                // frame; pinch / double-tap zoom down to grain
                // level). Everything else starts below the fold -
                // scroll the photo up to reach it, the iOS Photos
                // arrangement from Jared's reference video.
                ZoomableImageView(url: displayURL(for: shot))
                    .frame(maxWidth: .infinity)
                    .containerRelativeFrame(.vertical)
                    .background(Color.black)
                    .task(id: shot.id) {
                        shareZipURL = nil
                        if case .developed = shot.state {
                            shareZipURL = buildShareZip(for: shot)
                        }
                        onShareReady(shareZipURL)
                    }

                VStack(alignment: .leading, spacing: 16) {
                    // Title + capture record sit directly under the
                    // print, above the Stages card (2026-12-17).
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
                .padding(16)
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

