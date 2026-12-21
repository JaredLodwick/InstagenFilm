//
//  FilmRoll.swift
//  InstagenFilm
//
//  The roll + lab model layer for the film-simulation fork.
//
//  A capture is a roll of film, not a job: the shutter stays live, every
//  shot is enqueued automatically, and development happens here - on a
//  serial background queue, one shot at a time (FilmEngine is heavy and
//  is not safe for concurrent develop() calls) - while the user keeps
//  shooting or watches progress in the library (FilmRollView).
//
//  Hand-off contract (PHASE2-NOTES.md §4): the queue consumes the
//  existing `CameraEngine.onCapture` delivery, a `CapturedPhoto`.
//  `capture.image` is the cropped 2:3 preview (orientation .up);
//  `capture.rawImageData` is the full-sensor DNG negative, when the
//  capture shot RAW. The DNG bytes are persisted per shot at enqueue
//  time - the negative is always kept, which is what makes
//  re-development on a different stock possible.
//  `capture.processedImageData` is Apple's processed photo exactly
//  as delivered (full sensor frame, uncropped, Apple's own auto
//  brightness/contrast/colour rendering). For RAW shots it is
//  persisted too, as the shot's "normal photo" - the development
//  reference every tuning decision is judged against (see
//  DEV-DATA-NOTES.md). Development never reads it; it is data,
//  not an input.
//

import Foundation
import Combine
import CoreVideo
import CoreImage
import ImageIO
import UIKit
import Photos

/// User-tunable simulation overrides (the Lab Controls panel in the
/// shot detail view), stored on the shot and applied over the stock
/// preset at develop time. Balance/exposure/halation/grain are
/// multipliers on the stock's values; contrast/lift/gamma are absolute.
public struct FilmOverrides: Codable, Equatable {
    public var exposureScale: Float?
    public var paperContrast: Float?
    public var printLift: Float?
    public var displayGamma: Float?
    public var balanceR: Float?
    public var balanceG: Float?
    public var balanceB: Float?
    public var halationStrength: Float?
    /// Multiplier on every layer's crystal size: larger crystals =
    /// fewer per pixel = chunkier, stronger grain.
    public var grainSize: Float?

    public init() {}

    public func applied(to stock: FilmStock) -> FilmStock {
        var s = stock
        if let v = exposureScale { s.exposureScale *= v }
        if let v = paperContrast { s.paperContrast = v }
        if let v = printLift { s.printLift = v }
        if let v = displayGamma { s.displayGamma = v }
        if let v = balanceR { s.printBalance.x *= v }
        if let v = balanceG { s.printBalance.y *= v }
        if let v = balanceB { s.printBalance.z *= v }
        if let v = halationStrength { s.halationStrength *= v }
        if let v = grainSize {
            for i in s.layers.indices { s.layers[i].crystalSize *= v }
        }
        return s
    }

    /// Short one-line summary for the diagnostics record.
    public var summary: String {
        var parts: [String] = []
        if let v = exposureScale { parts.append("exp x\(v)") }
        if let v = paperContrast { parts.append("contrast \(v)") }
        if let v = printLift { parts.append("lift \(v)") }
        if let v = displayGamma { parts.append("gamma \(v)") }
        if balanceR != nil || balanceG != nil || balanceB != nil {
            parts.append("balance (\(balanceR ?? 1),\(balanceG ?? 1),\(balanceB ?? 1))")
        }
        if let v = halationStrength { parts.append("halation x\(v)") }
        if let v = grainSize { parts.append("grain x\(v)") }
        return parts.isEmpty ? "none" : parts.joined(separator: " ")
    }
}

/// Global lab settings: the overrides applied to every new capture.
/// Persisted in UserDefaults. Each capture snapshots the current
/// value onto its FilmShot at enqueue time, so a shot keeps the
/// settings it was developed with and later changes never rewrite
/// older shots.
public final class FilmLabSettings: ObservableObject {
    @Published public var overrides: FilmOverrides? {
        didSet { persist() }
    }

    // v2 (Dec 16, 2026): the viewfinder Lab Controls were retired
    // (the stocks are dialed in), and the v1 value still carried
    // the dialed session's overrides - exposure ~0.76, contrast
    // ~0.70, gamma ~2.10, balance up to ~1.59 - which the enqueue
    // snapshot would have kept applying to every new capture with
    // no UI left to change them. That dialed look survives as the
    // Verity 640 stock itself, so v2 starts neutral: captures
    // develop the pure loaded stock.
    private static let defaultsKey = "filmLab.globalOverrides.v2"

    public init() {
        var loaded: FilmOverrides?
        if let data = UserDefaults.standard.data(forKey: Self.defaultsKey) {
            loaded = try? JSONDecoder().decode(FilmOverrides.self, from: data)
        }
        overrides = loaded
    }

    private func persist() {
        if let overrides, let data = try? JSONEncoder().encode(overrides) {
            UserDefaults.standard.set(data, forKey: Self.defaultsKey)
        } else {
            UserDefaults.standard.removeObject(forKey: Self.defaultsKey)
        }
    }
}

// MARK: - Stock identity

/// Stable, persistable identity for a FilmStock preset. FilmStock itself
/// is a pure parameter struct with no id; the roll stores this instead
/// and resolves it back to the preset at develop time.
public enum FilmStockID: String, Codable, CaseIterable, Identifiable {
    // Picker order (Dec 16, 2026): declaration order IS the
    // menu order (allCases), arranged so visually similar
    // stocks sit next to each other, all monochrome after all
    // colour. True Color 160 leads (added Dec 19, 2026): it is
    // the default stock and the neutral reference the others
    // lean away from. Cool family next (Glacier -> Vesper -> Verity),
    // Tungsten and split-tone Marquee bridging to warm,
    // Verdant's green-gold into neutral Solstice and vivid
    // Solana, then the warm pair Ember -> Impossible, the soft
    // pair Blush -> Keepsake last among colour; mono runs clean
    // (Argent) to pushed (Carbon) with sepia Umber at the very
    // end. Persistence note: saved rolls store the raw value
    // STRINGS, so reordering declarations is safe - but a raw
    // value must never be RENAMED, or old rolls lose their stock.
    case trueColor160
    case glacier200D
    case vesper640T
    case verity640
    case tungsten800T
    case marquee
    case verdant400D
    case solstice400D
    case solana100D
    case ember250D
    case impossible640T
    case blush320T
    case keepsake400
    case argent400
    case technoirBW
    case carbon1600
    case umber200

    public var id: String { rawValue }

    public var stock: FilmStock {
        switch self {
        case .trueColor160: return .trueColor160
        case .tungsten800T: return .tungsten800T
        case .vesper640T: return .vesper640T
        case .solstice400D: return .solstice400D
        case .verity640: return .verity640
        case .technoirBW: return .technoirBW
        case .impossible640T: return .impossible640T
        case .verdant400D: return .verdant400D
        case .glacier200D: return .glacier200D
        case .ember250D: return .ember250D
        case .blush320T: return .blush320T
        case .solana100D: return .solana100D
        case .keepsake400: return .keepsake400
        case .marquee: return .marquee
        case .argent400: return .argent400
        case .carbon1600: return .carbon1600
        case .umber200: return .umber200
        }
    }

    public var displayName: String { stock.name }

    /// The stock's rated (box) ISO. The camera pins its
    /// capture ISO to the loaded stock's rating - the
    /// film IS the ISO selector (Jared, 2026-12-21: on a
    /// film camera you set the ISO to match your film;
    /// auto ISO is a digital-camera thing). Marquee and
    /// Technoir carry no number in their names: Marquee
    /// is rated 500 and Technoir 400 (Apollo's picks -
    /// Jared to correct).
    public var ratedISO: Float {
        switch self {
        case .trueColor160: return 160
        case .glacier200D: return 200
        case .vesper640T: return 640
        case .verity640: return 640
        case .tungsten800T: return 800
        case .marquee: return 500
        case .verdant400D: return 400
        case .solstice400D: return 400
        case .solana100D: return 100
        case .ember250D: return 250
        case .impossible640T: return 640
        case .blush320T: return 320
        case .keepsake400: return 400
        case .argent400: return 400
        case .technoirBW: return 400
        case .carbon1600: return 1600
        case .umber200: return 200
        }
    }
}

// MARK: - Shot

/// One exposed frame on the roll.
public struct FilmShot: Identifiable, Codable, Equatable {

    public enum State: Codable, Equatable {
        case queued
        case developing(progress: Double)
        case developed
        case failed(message: String)

        /// Counts toward the camera screen's developing badge.
        public var isActive: Bool {
            switch self {
            case .queued, .developing: return true
            case .developed, .failed: return false
            }
        }
    }

    public let id: UUID
    public let capturedAt: Date

    /// The stock that was "loaded" when this shot was taken (or chosen
    /// for a re-development). Development always uses this stock, never
    /// whatever happens to be loaded later.
    public var stockID: FilmStockID

    public var state: State

    /// The negative: the full-sensor DNG, stored verbatim. Nil when the
    /// capture had no RAW companion (older/front cameras, formats
    /// without RAW) - then the companion JPEG is the only negative.
    public var dngFilename: String?

    /// Full-resolution processed companion (today's `CapturedPhoto.image`)
    /// as a JPEG. Always present: it is the develop fallback when there
    /// is no DNG or RAW decoding fails, and its aspect ratio is the
    /// framing contract for the print crop.
    public var companionFilename: String

    /// The "normal photo": Apple's processed rendering of this
    /// capture exactly as delivered (full sensor frame, uncropped -
    /// unlike `companionFilename`, which is the 2:3-cropped preview
    /// re-encoded as JPEG), stored verbatim in its delivered format
    /// (`.heic` or `.jpg`, per the file's extension). Present only
    /// for RAW shots, where it is a distinct artifact alongside the
    /// negative: the reference the print is tuned against, shown in
    /// the detail view's Stages section and carried in the share
    /// package as `normal-photo.jpg`. Nil for companion-only shots
    /// (there the companion IS the input; there is no second
    /// rendering to keep) and for shots captured before this field
    /// existed. Development never reads it.
    public var normalPhotoFilename: String? = nil

    /// Small (<=600 px) JPEG derived from the companion, for grid display
    /// while a shot is queued/developing.
    public var previewFilename: String

    /// The developed print (JPEG), once development succeeds.
    public var developedFilename: String?

    /// The developed print's HDR master (HEIC with an ISO gain
    /// map), once development produced one. Nil when HDR was
    /// unavailable for the shot - the SDR JPEG above is always
    /// written and remains the compatibility print. The shot
    /// detail view and Save to Photos prefer this file when
    /// present; share sheets keep using the JPEG.
    public var developedHDRFilename: String? = nil

    /// Per-shot pipeline diagnostics (stage sizes, formats, orientation,
    /// path taken, timings), written by the development queue and shown
    /// in the shot detail view. This is the primary bug-hunting record
    /// while the film pipeline is under development - see
    /// docs/film-pipeline.md.
    public var diagnostics: String?

    /// Debug renders of intermediate stages (PNG), written next to the
    /// print during development: the decoded linear negative (gamma
    /// lifted for visibility) and the engine's developed output before
    /// print finishing. Shown in the detail view's Diagnostics section.
    public var debugDecodedFilename: String?
    public var debugDevelopedFilename: String?

    /// More debug stage renders (dev-data pass 2), written alongside
    /// the two above during development: the developed negative
    /// rendered AS a negative (lightbox view - inverted, with the
    /// stock's orange base + mask on colour stocks), the CMY dye
    /// separations as one labelled triptych, the clean develop
    /// (expected crystal activation - the print's tonality with
    /// zero grain), and the halation extraction mask. All are side
    /// renders for tuning; development never reads them back.
    public var debugNegativeFilename: String?
    public var debugLayersFilename: String?
    public var debugCleanFilename: String?
    public var debugHalationFilename: String?

    /// Per-shot engine seed: the same seed + stock + negative always
    /// develops identically. Re-developments reuse the source shot's
    /// seed so grain placement is comparable across stocks.
    public var seed: UInt32

    /// Companion aspect ratio (width / height) in display orientation.
    /// The RAW path center-crops the developed full-sensor print to
    /// this aspect - the 2:3 print crop (PHASE2-NOTES §4).
    public var companionAspect: Double

    public var developmentStartedAt: Date?
    public var developedAt: Date?

    /// Set on entries created by re-development: the shot whose negative
    /// this entry shares.
    public var redevelopedFrom: UUID?

    /// Lab Controls overrides applied over the stock preset when this
    /// shot develops. Nil = pure stock.
    public var overrides: FilmOverrides? = nil

    /// Auto-print factors the lab measured from this shot's developed
    /// density and folded into its print (FilmEngine's minilab stage):
    /// one exposure factor, per-print-channel balance multipliers
    /// [R, G, B], and a contrast multiplier on the stock's paper
    /// contrast. Nil for shots developed before the corresponding
    /// factor existed (contrast: before the two-factor solve).
    /// Rewritten on every (re-)development. The grain cloud viewer
    /// folds these back in via `effectiveStock` so it inverts the
    /// print with the values that actually made it.
    public var autoPrintExposure: Float? = nil
    public var autoPrintBalance: [Float]? = nil
    public var autoPrintContrast: Float? = nil

    /// One-line capture-settings record from capture time
    /// (`CapturedPhoto.captureDiagnostics`: HDR toggle state, quality
    /// prioritization, requested RAW format). Written into the shot's
    /// diagnostics verbatim at develop time so a share package states
    /// how the shot was captured without a console. Nil for shots
    /// captured before the instrumentation existed.
    public var captureInfo: String? = nil

    public var negativeIsRAW: Bool { dngFilename != nil }
}

extension FilmShot {

    /// The stock this shot's print was actually made with, composed
    /// in the lab's application order: preset -> stored auto-print
    /// factors -> the shot's Lab Controls overrides. (The engine
    /// folds auto-print into a stock that already carries the
    /// overrides. Print balance composition is multiplication, so
    /// the two orders land on the same values; for paper contrast
    /// the equivalence runs the other way - the engine abstains
    /// from its contrast solve when an override sets one, so both
    /// orders end at the user's absolute value.) The grain cloud
    /// viewer inverts the print with exactly this stock.
    public var effectiveStock: FilmStock {
        var s = stockID.stock
        if let exposure = autoPrintExposure {
            let stored = autoPrintBalance
            func channel(_ index: Int) -> Float {
                guard let stored, stored.count > index else { return 1 }
                return stored[index]
            }
            s = s.applyingAutoPrint(exposure: exposure,
                                    balance: SIMD3<Float>(channel(0), channel(1), channel(2)),
                                    contrast: autoPrintContrast ?? 1)
        }
        return overrides?.applied(to: s) ?? s
    }
}

// MARK: - Store

/// Owns the roll's persistence: a JSON index plus media files, all in
/// `Documents/FilmRoll/`. UI-facing (ObservableObject); all mutation
/// happens on the main actor - the development queue hops here.
@MainActor
public final class FilmRollStore: ObservableObject {

    /// All shots, newest first.
    @Published public private(set) var shots: [FilmShot] = []

    /// Queued + developing count, for the camera screen's roll badge.
    public var developingCount: Int {
        shots.filter { $0.state.isActive }.count
    }

    public let rollDirectory: URL
    private let indexURL: URL

    public init(documentsDirectory: URL? = nil) {
        let documents = documentsDirectory
            ?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        rollDirectory = documents.appendingPathComponent("FilmRoll", isDirectory: true)
        indexURL = rollDirectory.appendingPathComponent("index.json")
        try? FileManager.default.createDirectory(at: rollDirectory, withIntermediateDirectories: true)
        load()
    }

    public func url(for filename: String) -> URL {
        rollDirectory.appendingPathComponent(filename)
    }

    public func shot(id: UUID) -> FilmShot? {
        shots.first { $0.id == id }
    }

    public func contains(id: UUID) -> Bool {
        shots.contains { $0.id == id }
    }

    public func insert(_ shot: FilmShot) {
        shots.removeAll { $0.id == shot.id }
        shots.insert(shot, at: 0)
        shots.sort { $0.capturedAt > $1.capturedAt }
        persist()
    }

    /// Apply a mutation to one shot and persist. No-op if the shot is
    /// gone (e.g. deleted while it was developing).
    public func mutateShot(id: UUID, _ mutate: (inout FilmShot) -> Void) {
        guard let index = shots.firstIndex(where: { $0.id == id }) else { return }
        mutate(&shots[index])
        persist()
    }

    /// Remove a shot and its files. Files shared with re-development
    /// entries (negative, companion, preview) are only deleted when this
    /// was the last shot referencing them; the developed print is always
    /// per-shot and always deleted.
    public func deleteShot(id: UUID) {
        guard let index = shots.firstIndex(where: { $0.id == id }) else { return }
        let shot = shots.remove(at: index)

        let fm = FileManager.default
        if let developed = shot.developedFilename {
            try? fm.removeItem(at: url(for: developed))
        }
        if let hdr = shot.developedHDRFilename {
            try? fm.removeItem(at: url(for: hdr))
        }
        // Debug stage renders are per-shot too (every development
        // writes its own set), so they go with the print.
        for filename in [shot.debugDecodedFilename, shot.debugDevelopedFilename,
                         shot.debugNegativeFilename, shot.debugLayersFilename,
                         shot.debugCleanFilename, shot.debugHalationFilename].compactMap({ $0 }) {
            try? fm.removeItem(at: url(for: filename))
        }
        let survivors = shots
        for filename in [shot.dngFilename, shot.companionFilename, shot.previewFilename, shot.normalPhotoFilename].compactMap({ $0 }) {
            let stillReferenced = survivors.contains {
                $0.dngFilename == filename || $0.companionFilename == filename || $0.previewFilename == filename || $0.normalPhotoFilename == filename
            }
            if !stillReferenced {
                try? fm.removeItem(at: url(for: filename))
            }
        }
        persist()
    }

    // MARK: Persistence

    private func persist() {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(shots) else { return }
        try? data.write(to: indexURL, options: .atomic)
    }

    private func load() {
        guard let data = try? Data(contentsOf: indexURL) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let decoded = try? decoder.decode([FilmShot].self, from: data) {
            shots = decoded.sorted { $0.capturedAt > $1.capturedAt }
        }
    }
}

// MARK: - Development queue

/// Serial lab: consumes queued shots one at a time on a background
/// queue, develops each with FilmEngine, and writes the print back to
/// the roll. Fire-and-forget from the camera's perspective - enqueueing
/// never blocks the shutter.
public final class DevelopmentQueue: ObservableObject {

    private let store: FilmRollStore

    /// Serial by design: one development at a time (engine constraint,
    /// and full-sensor buffers are large).
    private let workQueue = DispatchQueue(label: "film.lab.development")
    /// File preparation for fresh captures (negative,
    /// companion, preview writes) runs on its own queue so a
    /// shot's files - and its row in the roll - land within a
    /// few hundred milliseconds of the shutter, even while
    /// another shot is mid-development on the work queue.
    /// Developments themselves stay strictly serial, first
    /// in first out (Jared, 2026-12-19: a three-shot burst
    /// showed only the developing shot in the roll; the
    /// others appeared one by one as each finished, because
    /// the store insert waited for the head of the queue).
    private let prepQueue = DispatchQueue(label: "film.lab.prep")

    // MARK: Capture-first priority

    /// Capture is priority zero (Jared, field test 2026-12-19):
    /// while the camera session is live, the viewfinder's frame
    /// rate and the shutter come first, so development runs at
    /// utility QoS and a new development does not START within
    /// a short settle window after the most recent capture -
    /// the moment the capture pipeline (RAW processing,
    /// companion encode, the save) is at its busiest. When the
    /// gallery opens, the session stops, and the lab takes
    /// foreground priority and runs flat out. The orchestrator
    /// drives this from session start/stop; the default is
    /// capture-first, the camera being the app's home state.
    /// The flag is lock-guarded: it is set from the camera's
    /// threads and read on the work queue.
    private let captureFirstLock = NSLock()
    private var captureFirstStorage = true
    private var captureFirst: Bool {
        captureFirstLock.lock()
        defer { captureFirstLock.unlock() }
        return captureFirstStorage
    }

    /// The QoS a fresh kick of the work loop runs at in the
    /// current mode. A mode flip applies from the next shot
    /// onward - a development in flight is never preempted.
    private var currentQoS: DispatchQoS {
        captureFirst ? .utility : .userInitiated
    }

    /// Called by the camera orchestrator when the session
    /// starts (true) and stops (false - the gallery is open,
    /// or the camera view went away). Leaving capture-first
    /// kicks the queue so a waiting backlog starts at full
    /// priority immediately.
    func setCaptureFirst(_ value: Bool) {
        captureFirstLock.lock()
        let changed = captureFirstStorage != value
        captureFirstStorage = value
        captureFirstLock.unlock()
        guard changed else { return }
        AppLogger.shared.log(.info, "FilmLab",
            value ? "capture-first ON: development yields to the camera"
                  : "capture-first OFF: gallery open, development at full priority")
        if !value {
            workQueue.async(qos: .userInitiated) { [weak self] in
                self?.processNext()
            }
        }
    }

    /// When the most recent capture was enqueued (workQueue
    /// only): the capture-first settle window is measured
    /// from here.
    private var lastEnqueueAt = Date.distantPast
    /// A delayed kick for the settle window is already
    /// scheduled (workQueue only).
    private var settleKickPending = false

    /// Work items and engine state live only on `workQueue`.
    private var pending: [PendingWork] = []
    private var submittedIDs: Set<UUID> = []
    private var isProcessing = false
    private var engine: FilmEngine?
    private var engineUnavailable = false

    /// Passthrough context (no color management): engine output is
    /// already display-referred, and the rotate/crop print steps must
    /// not re-grade it.
    private let passthroughContext = CIContext(options: [
        .workingColorSpace: NSNull(),
        .outputColorSpace: NSNull(),
    ])

    /// Global lab settings, snapshotted onto each capture at enqueue.
    private let settings: FilmLabSettings?

    public init(store: FilmRollStore, settings: FilmLabSettings? = nil) {
        self.store = store
        self.settings = settings
    }

    private struct PendingWork {
        var shot: FilmShot
        /// Capture payload, present only for fresh enqueues: the files
        /// are written on the prep queue as soon as the capture is
        /// submitted, and the shot is inserted into the store right
        /// after its negative exists on disk (so a kill in between
        /// leaves no phantom row) - promptly, not at the head of
        /// the development queue, so waiting shots are visible in
        /// the roll while they wait.
        var rawData: Data?
        var companionImage: UIImage?
        /// Apple's processed photo as delivered, present only for
        /// fresh RAW enqueues: written verbatim to the shot's
        /// `normalPhotoFilename` by `materializeFiles`.
        var normalPhotoData: Data? = nil
        var filesReady: Bool
        /// Engine-failure retry count (transient failures like the
        /// background-GPU error requeue instead of failing the shot).
        var attempts: Int = 0
    }

    // MARK: Enqueue

    /// Enqueue a fresh capture with the stock loaded at capture time.
    /// Called from the capture hand-off (`CameraEngine.onCapture` via
    /// the orchestrator's rewritten `handleProcessedPhoto`).
    @MainActor
    @discardableResult
    func enqueue(capture: CapturedPhoto, stockID: FilmStockID) -> FilmShot {
        let id = UUID()
        let image = capture.image
        let aspect = image.size.height > 0
            ? Double(image.size.width / image.size.height)
            : 2.0 / 3.0
        var shot = FilmShot(
            id: id,
            capturedAt: Date(),
            stockID: stockID,
            state: .queued,
            dngFilename: capture.rawImageData != nil ? "\(id.uuidString)-negative.dng" : nil,
            companionFilename: "\(id.uuidString)-companion.jpg",
            previewFilename: "\(id.uuidString)-preview.jpg",
            developedFilename: nil,
            seed: UInt32.random(in: UInt32.min ... UInt32.max),
            companionAspect: aspect,
            developmentStartedAt: nil,
            developedAt: nil,
            redevelopedFrom: nil
        )
        // Snapshot the global lab settings (dialed in from the
        // viewfinder sheet) onto this capture.
        shot.overrides = settings?.overrides
        // And the capture-settings record, for the diagnostics.
        shot.captureInfo = capture.captureDiagnostics
        // RAW shots also keep Apple's processed rendering as the
        // normal photo, from the bytes already in memory - no
        // re-capture, no photo-library write. Companion-only shots
        // get none: their companion is the input itself.
        var normalPhotoData: Data?
        if capture.rawImageData != nil, let processedData = capture.processedImageData {
            shot.normalPhotoFilename = "\(id.uuidString)-normal.\(Self.normalPhotoExtension(for: processedData))"
            normalPhotoData = processedData
        }
        submit(PendingWork(shot: shot,
                           rawData: capture.rawImageData,
                           companionImage: image,
                           normalPhotoData: normalPhotoData,
                           filesReady: false))
        return shot
    }

    /// Re-develop an existing shot's negative on a different stock.
    /// Replace-with-new-entry semantics: the source entry and its print
    /// stay untouched; the new entry shares the negative, companion and
    /// preview files (the store's delete is reference-counted) and
    /// reuses the source seed.
    @MainActor
    @discardableResult
    public func redevelop(shotID: UUID, stockID: FilmStockID) -> FilmShot? {
        guard let source = store.shot(id: shotID) else { return nil }
        var shot = FilmShot(
            id: UUID(),
            capturedAt: Date(),
            stockID: stockID,
            state: .queued,
            dngFilename: source.dngFilename,
            companionFilename: source.companionFilename,
            previewFilename: source.previewFilename,
            developedFilename: nil,
            seed: source.seed,
            companionAspect: source.companionAspect,
            developmentStartedAt: nil,
            developedAt: nil,
            redevelopedFrom: source.id
        )
        shot.overrides = source.overrides
        // Same negative, same capture: the capture record carries over.
        shot.captureInfo = source.captureInfo
        // And the same normal photo: the entry shares the file (the
        // store's delete is reference-counted, as for the negative).
        shot.normalPhotoFilename = source.normalPhotoFilename
        store.insert(shot)
        submit(PendingWork(shot: shot, rawData: nil, companionImage: nil, filesReady: true))
        return shot
    }

    /// Re-develop THIS entry in place with Lab Controls overrides: the
    /// negative is untouched, the entry's print and diagnostics are
    /// replaced by the new development. This is the tuning loop - the
    /// stock re-develop (new entry) stays separate.
    @MainActor
    public func redevelopInPlace(shotID: UUID, overrides: FilmOverrides?) {
        guard store.shot(id: shotID) != nil else { return }
        store.mutateShot(id: shotID) {
            $0.overrides = overrides
            $0.state = .queued
            $0.developmentStartedAt = nil
        }
        guard let shot = store.shot(id: shotID) else { return }
        submit(PendingWork(shot: shot, rawData: nil, companionImage: nil, filesReady: true))
    }

    /// Re-enqueue everything a previous run left unfinished. Call once
    /// at launch (the app entry does, after prewarm).
    @MainActor
    public func resume() {
        let stuck = store.shots.filter { $0.state.isActive }
        for shot in stuck {
            if case .developing = shot.state {
                store.mutateShot(id: shot.id) { $0.state = .queued; $0.developmentStartedAt = nil }
            }
            submit(PendingWork(shot: shot, rawData: nil, companionImage: nil, filesReady: true))
        }
    }

    // MARK: Work loop (workQueue only below this line, except store hops)

    private func submit(_ work: PendingWork) {
        if work.filesReady {
            enqueuePending(work)
            return
        }
        // Fresh capture: write its files and put it in the
        // roll NOW, on the prep queue - never behind a
        // development already running on the work queue.
        prepQueue.async(qos: currentQoS) { [weak self] in
            guard let self else { return }
            var work = work
            self.materializeFiles(for: &work)
            let shot = work.shot
            self.onMainSync { [store] in store.insert(shot) }
            work.filesReady = true
            self.enqueuePending(work)
        }
    }

    /// Append a files-ready work item to the development
    /// queue and kick the loop. Work-queue state only.
    private func enqueuePending(_ work: PendingWork) {
        workQueue.async(qos: currentQoS) { [weak self] in
            guard let self else { return }
            guard !self.submittedIDs.contains(work.shot.id) else { return }
            self.submittedIDs.insert(work.shot.id)
            self.pending.append(work)
            self.lastEnqueueAt = Date()
            self.processNext()
        }
    }

    private func processNext() {
        guard !isProcessing, !pending.isEmpty else { return }

        // iOS forbids GPU work from a backgrounded app (the Metal
        // command buffer aborts with BackgroundExecutionNotPermitted).
        // Development waits for the foreground instead of failing.
        let appState = onMainSync { UIApplication.shared.applicationState }
        if appState == .background {
            AppLogger.shared.log(.info, "FilmLab", "queue paused: app is backgrounded (GPU work not permitted); will resume on foreground")
            awaitForeground()
            return
        }

        // Capture-first settle: in the second after a shutter
        // press the capture pipeline is at its busiest, which
        // is exactly when the viewfinder must not stutter.
        // While the camera is live, a development waits out
        // the settle window from the most recent enqueue; a
        // delayed kick starts it when the window passes.
        if captureFirst {
            let earliest = lastEnqueueAt.addingTimeInterval(1.0)
            let now = Date()
            if now < earliest, !settleKickPending {
                settleKickPending = true
                workQueue.asyncAfter(deadline: .now() + earliest.timeIntervalSince(now)) { [weak self] in
                    guard let self else { return }
                    self.settleKickPending = false
                    self.processNext()
                }
                return
            }
        }

        isProcessing = true
        var work = pending.removeFirst()

        // Files are always ready here: fresh captures are
        // materialized and inserted by submit's prep step
        // before they ever join this queue.
        if develop(work.shot, attempts: work.attempts) {
            // Transient engine failure: requeue at the head for a retry
            // instead of failing the shot.
            work.attempts += 1
            pending.insert(work, at: 0)
        } else {
            submittedIDs.remove(work.shot.id)
        }
        isProcessing = false
        processNext()
    }

    private var foregroundObserver: NSObjectProtocol?

    /// One-shot: when the app next becomes active, kick the queue.
    private func awaitForeground() {
        guard foregroundObserver == nil else { return }
        foregroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification,
            object: nil, queue: .main) { [weak self] _ in
                guard let self else { return }
                if let observer = self.foregroundObserver {
                    NotificationCenter.default.removeObserver(observer)
                    self.foregroundObserver = nil
                }
                self.workQueue.async(qos: self.currentQoS) { self.processNext() }
            }
    }

    /// Write the negative (DNG verbatim), the companion JPEG, the
    /// normal photo (RAW shots: Apple's delivered bytes verbatim)
    /// and the preview thumbnail for a fresh enqueue.
    private func materializeFiles(for work: inout PendingWork) {
        let shot = work.shot
        if let rawData = work.rawData, let dngFilename = shot.dngFilename {
            try? rawData.write(to: store.url(for: dngFilename), options: .atomic)
        }
        if let normalPhotoData = work.normalPhotoData, let normalFilename = shot.normalPhotoFilename {
            try? normalPhotoData.write(to: store.url(for: normalFilename), options: .atomic)
        }
        if let image = work.companionImage {
            if let data = image.jpegData(compressionQuality: 0.92) {
                try? data.write(to: store.url(for: shot.companionFilename), options: .atomic)
            }
            if let thumb = Self.downscaled(image, maxDimension: 600),
               let data = thumb.jpegData(compressionQuality: 0.8) {
                try? data.write(to: store.url(for: shot.previewFilename), options: .atomic)
            }
        }
        work.rawData = nil
        work.companionImage = nil
        work.normalPhotoData = nil
        work.filesReady = true
    }

    // MARK: Develop one shot

    /// Develops one shot. Returns true when the caller should requeue
    /// the work item for a retry (transient engine failure).
    private func develop(_ shot: FilmShot, attempts: Int) -> Bool {
        let id = shot.id
        updateShot(id) {
            $0.state = .developing(progress: 0)
            $0.developmentStartedAt = Date()
        }

        // Diagnostics: every stage appends one line; the joined text is
        // stored on the shot (detail view shows it) and mirrored to
        // AppLogger under "FilmLab". See docs/film-pipeline.md.
        var diag: [String] = []
        func note(_ line: String) {
            diag.append(line)
            AppLogger.shared.log(.info, "FilmLab", "[\(id.uuidString.prefix(8))] \(line)")
        }
        func fail(_ message: String) {
            note("FAILED: \(message)")
            let text = diag.joined(separator: "\n")
            updateShot(id) {
                $0.state = .failed(message: message)
                $0.developmentStartedAt = nil
                $0.diagnostics = text
            }
        }
        note("develop start: stock=\(shot.stockID.displayName) seed=\(shot.seed) companionAspect=\(String(format: "%.4f", shot.companionAspect))")
        if let captureInfo = shot.captureInfo {
            note(captureInfo)
        }

        guard let engine = resolveEngine() else {
            fail("Film engine unavailable (Metal)")
            return false
        }

        // Resolve the input: full-sensor RAW negative when we have one,
        // companion JPEG otherwise (and as the RAW-decode fallback).
        var inputBuffer: CVPixelBuffer?
        var inputIsSRGB = true
        var usedRAWPath = false
        var rawData: Data?
        var debugDecodedFilename: String?
        if let dngFilename = shot.dngFilename {
            rawData = try? Data(contentsOf: store.url(for: dngFilename))
            if let rawData {
                note("negative: DNG \(rawData.count) bytes")
                if let linear = RawPhotoDecoder.shared.decodeLinear(rawData) {
                    inputBuffer = linear
                    inputIsSRGB = false
                    usedRAWPath = true
                    note("decode: \(Self.describe(linear))")
                    let name = "\(id.uuidString)-debug-decoded.png"
                    if writeDebugPNG(from: linear, to: store.url(for: name), gamma: 0.45) {
                        debugDecodedFilename = name
                    }
                } else {
                    note("decode: FAILED (decoder returned nil) - falling back to companion")
                }
            } else {
                note("negative: DNG file unreadable - falling back to companion")
            }
        }
        // RAW shots: state what Apple delivered as the normal photo
        // (kept alongside the negative, never developed from), so
        // the share package records the reference's dimensions and
        // size next to the negative's.
        if shot.dngFilename != nil, let normalFilename = shot.normalPhotoFilename {
            let normalURL = store.url(for: normalFilename)
            if let attrs = try? FileManager.default.attributesOfItem(atPath: normalURL.path),
               let bytes = attrs[.size] as? Int {
                if let dims = Self.pixelDimensions(of: normalURL) {
                    note("companion: \(dims.width)x\(dims.height) \(bytes) bytes")
                } else {
                    note("companion: pixel dimensions unreadable (\(bytes) bytes)")
                }
            } else {
                note("companion: normal photo file unreadable")
            }
        }
        if inputBuffer == nil {
            guard let companion = UIImage(contentsOfFile: store.url(for: shot.companionFilename).path),
                  let buffer = Self.pixelBuffer(from: companion) else {
                fail("Negative could not be read")
                return false
            }
            inputBuffer = buffer
            inputIsSRGB = true
            usedRAWPath = false
            note("input: companion JPEG \(Int(companion.size.width))x\(Int(companion.size.height)) -> \(Self.describe(buffer))")
            // The negative must be visible for EVERY shot, not just
            // RAW ones: render the companion input as the debug
            // decoded image exactly the way the RAW path renders the
            // decoded DNG (same gamma, same filename convention), so
            // debugDecodedFilename is always set after development.
            let name = "\(id.uuidString)-debug-decoded.png"
            if writeDebugPNG(from: buffer, to: store.url(for: name), gamma: 0.45) {
                debugDecodedFilename = name
            }
        }
        guard let input = inputBuffer else { return false } // unreachable; satisfies the compiler
        note("path: \(usedRAWPath ? "RAW" : "companion") inputIsSRGB=\(inputIsSRGB)")

        let stock = shot.overrides?.applied(to: shot.stockID.stock) ?? shot.stockID.stock
        if let overrides = shot.overrides {
            note("overrides: \(overrides.summary)")
        }
        // An explicit Lab Controls contrast is an absolute darkroom
        // choice: tell the engine so its auto-print stage abstains
        // from the contrast solve and prints at exactly that grade.
        let userSetContrast = shot.overrides?.paperContrast != nil
        let engineStart = Date()
        var appliedAutoPrint: AutoPrintResult?
        // Dev-data pass 2 stage renders: the engine hands each one
        // over synchronously while it develops; the full-frame
        // renders are written to the roll as they arrive, the three
        // dye-layer panels are collected (slimmed) and composed
        // into one triptych after development, below.
        let renderBox = DebugRenderBox()
        // HDR master hand-off, same pattern: the engine delivers
        // the gain result synchronously during development.
        let hdrBox = HDRResultBox()
        let developed = runEngine(engine, buffer: input, stock: stock,
                                  seed: shot.seed, inputIsSRGB: inputIsSRGB, shotID: id,
                                  userSetContrast: userSetContrast,
                                  onAutoPrint: { appliedAutoPrint = $0 },
                                  onDebugRender: { kind, buffer in
            switch kind {
            case .negative:
                let name = "\(id.uuidString)-debug-negative.png"
                if self.writeDebugPNG(from: buffer, to: self.store.url(for: name), gamma: 1.0) {
                    renderBox.negativeFilename = name
                }
            case .clean:
                let name = "\(id.uuidString)-debug-clean.png"
                if self.writeDebugPNG(from: buffer, to: self.store.url(for: name), gamma: 1.0) {
                    renderBox.cleanFilename = name
                }
            case .halationMask:
                let name = "\(id.uuidString)-debug-halation.png"
                if self.writeDebugPNG(from: buffer, to: self.store.url(for: name), gamma: 1.0) {
                    renderBox.halationFilename = name
                }
            case .layer(let index):
                if let image = self.image(from: buffer),
                   let slim = Self.downscaled(image, maxDimension: 1600) {
                    renderBox.layerPanels[index] = slim
                }
            }
        }, onHDRMaster: { hdrBox.result = $0 })
        guard let developed else {
            // Engine failures are usually transient (the classic case:
            // iOS aborted the GPU work because the app was backgrounded
            // mid-development). Requeue a few times before giving up.
            if attempts < 3 {
                note("engine: FAILED (attempt \(attempts + 1) of 4) - requeueing for retry")
                let text = diag.joined(separator: "\n")
                updateShot(id) {
                    $0.state = .queued
                    $0.developmentStartedAt = nil
                    $0.diagnostics = text
                }
                return true
            }
            fail("Development failed")
            return false
        }
        note("engine: \(Self.describe(developed)) in \(String(format: "%.1f", Date().timeIntervalSince(engineStart)))s")
        if let appliedAutoPrint {
            // Instrumentation (bug #6): the input distribution, the
            // negative-metering factor it produced, and the
            // developed density's distribution, in pipeline order,
            // alongside the auto-print factors. These three lines
            // are what the next diagnosis runs on - they show where
            // the scene sat on the emulsion's operating band and
            // where the density landed.
            if let inputStats = appliedAutoPrint.inputStatistics {
                note(FilmEngine.inputDiagnosticsLine(inputStats))
                note(FilmEngine.negExposureDiagnosticsLine(factor: appliedAutoPrint.negExposureFactor, stats: inputStats))
            }
            if let density = appliedAutoPrint.densityPercentiles {
                note(FilmEngine.densityDiagnosticsLine(density))
            }
            // Full density histograms (dev-data pass 2): the exact
            // distribution behind the percentiles above, so an
            // offline solver replay needs no proxies.
            if let block = appliedAutoPrint.densityHistogramBlock {
                note(block)
            }
            note("autoPrint: exp x\(Self.formatFactor(appliedAutoPrint.exposure)) contrast x\(Self.formatFactor(appliedAutoPrint.contrast)) balance (\(Self.formatFactor(appliedAutoPrint.balance.x)), \(Self.formatFactor(appliedAutoPrint.balance.y)), \(Self.formatFactor(appliedAutoPrint.balance.z))) toe=\(Self.formatFactor(appliedAutoPrint.printToe)) balanceStr=\(Self.formatFactor(appliedAutoPrint.balanceStrength)) spread=\(Self.formatFactor(appliedAutoPrint.displaySpread))\(appliedAutoPrint.spreadCap.map { " spreadCapped=\($0)" } ?? "") cast=(\(Self.formatFactor(appliedAutoPrint.castTarget.x)), \(Self.formatFactor(appliedAutoPrint.castTarget.y)), \(Self.formatFactor(appliedAutoPrint.castTarget.z))) key=\(Self.formatFactor(appliedAutoPrint.printKey))")
            if appliedAutoPrint.spreadWarning {
                note("autoPrint: WARNING density spread implausibly small (luminance eff p92-p50 = \(Self.formatFactor(appliedAutoPrint.densitySpread ?? 0)))")
            }
        }
        var debugDevelopedFilename: String?
        let devName = "\(id.uuidString)-debug-developed.png"
        if writeDebugPNG(from: developed, to: store.url(for: devName), gamma: 1.0) {
            debugDevelopedFilename = devName
        }

        // Print finishing. RAW path only: apply the 2:3 print crop (to
        // the companion's aspect). No rotation: CIRAWFilter already
        // delivers its output in display orientation (verified on
        // device 2026-12-15 - a portrait shot decoded to a 3024x4032
        // upright buffer), so applying the DNG's EXIF orientation here
        // again double-rotated the print (bug #1, docs/film-pipeline.md).
        // The companion path is already cropped - develop it as-is.
        var print = developed
        if usedRAWPath, let rawData {
            let orientation = Self.exifOrientation(in: rawData)
            note("print: exifOrientation=\(orientation) (informational - decoder output is already display-oriented) targetAspect=\(String(format: "%.4f", shot.companionAspect))")
            if let finished = makePrint(from: developed, targetAspect: shot.companionAspect) {
                print = finished
                note("print: \(Self.describe(developed)) -> \(Self.describe(print))")
            } else {
                note("print: makePrint returned nil - using uncropped developed frame")
            }
        }

        // If the shot was deleted while developing, don't resurrect it.
        let stillExists = onMainSync { [store] in store.contains(id: id) }
        guard stillExists else { return false }

        let developedFilename = "\(id.uuidString)-developed.jpg"
        guard writeJPEG(from: print, to: store.url(for: developedFilename)) else {
            fail("Print could not be saved")
            return false
        }
        if let attrs = try? FileManager.default.attributesOfItem(atPath: store.url(for: developedFilename).path),
           let bytes = attrs[.size] as? Int {
            note("print: JPEG written \(bytes) bytes")
        }
        // HDR master: the finished print plus the engine's gain
        // buffer as an ISO gain map HEIC, written once the SDR
        // print is safely on disk. The gain buffer gets the same
        // print finishing (makePrint's crop is value-preserving
        // for a float buffer, so the map stays registered with
        // the print). Entirely optional: any failure is a
        // diagnostics note and the shot completes as SDR-only.
        var developedHDRFilename: String?
        if let hdr = hdrBox.result {
            if let gainBuffer = hdr.gainBuffer {
                var gainPrint = gainBuffer
                if usedRAWPath,
                   let finished = makePrint(from: gainBuffer,
                                            targetAspect: shot.companionAspect) {
                    gainPrint = finished
                }
                let hdrFilename = "\(id.uuidString)-developed-hdr.heic"
                // maxGain mirrors FilmEngine's gain cap (4.0).
                let outcome = HDRPhotoWriter.writeHEIC(
                    printBuffer: print, gainBuffer: gainPrint,
                    maxGain: 4.0, to: store.url(for: hdrFilename))
                if outcome.succeeded {
                    developedHDRFilename = hdrFilename
                    note("hdr: HEIC \(outcome.detail) peakEDR \(Self.formatFactor(hdr.peakEDR)) aboveSDR \(String(format: "%.1f", Double(hdr.fractionAboveSDR * 100)))% peakGain \(Self.formatFactor(hdr.peakGain))")
                } else {
                    note("hdr: encode failed (\(outcome.detail)) - SDR print unaffected")
                }
            } else {
                note("hdr: unavailable (\(hdr.note ?? "unknown")) - SDR print unaffected")
            }
        }
        // Compose the CMY separations triptych from the layer
        // panels the engine handed over (all three, or none).
        var debugLayersFilename: String?
        if renderBox.layerPanels.count == 3,
           let triptych = Self.composeLayerTriptych(panels: renderBox.layerPanels) {
            let name = "\(id.uuidString)-debug-layers.png"
            if let data = triptych.pngData(),
               (try? data.write(to: store.url(for: name), options: .atomic)) != nil {
                debugLayersFilename = name
            }
        }
        let writtenRenders = [renderBox.negativeFilename != nil ? "negative" : nil,
                              debugLayersFilename != nil ? "layers" : nil,
                              renderBox.cleanFilename != nil ? "clean" : nil,
                              renderBox.halationFilename != nil ? "halation" : nil]
            .compactMap { $0 }
        if !writtenRenders.isEmpty {
            note("debug renders: \(writtenRenders.joined(separator: ", "))")
        }

        let diagText = diag.joined(separator: "\n")
        updateShot(id) {
            $0.state = .developed
            $0.developedFilename = developedFilename
            $0.developedHDRFilename = developedHDRFilename
            $0.developedAt = Date()
            $0.developmentStartedAt = nil
            $0.diagnostics = diagText
            $0.debugDecodedFilename = debugDecodedFilename
            $0.debugDevelopedFilename = debugDevelopedFilename
            $0.debugNegativeFilename = renderBox.negativeFilename
            $0.debugLayersFilename = debugLayersFilename
            $0.debugCleanFilename = renderBox.cleanFilename
            $0.debugHalationFilename = renderBox.halationFilename
            $0.autoPrintExposure = appliedAutoPrint?.exposure
            $0.autoPrintBalance = appliedAutoPrint.map {
                [$0.balance.x, $0.balance.y, $0.balance.z]
            }
            $0.autoPrintContrast = appliedAutoPrint?.contrast
        }
        // Every finished print saves itself to the iOS Photos
        // library (2026-12-17: auto-save by default; the detail
        // view's Save to Photos button is gone).
        savePrintToPhotosLibrary(id: id,
                                 filename: developedHDRFilename ?? developedFilename)
        return false
    }

    /// Saves a finished print to the Photos library, preferring the
    /// HDR master (Photos ingests the HEIC with its gain map, as
    /// the old manual save did). Best-effort and asynchronous: the
    /// first call asks for add-only authorization; a denial or a
    /// failed write never fails the development - the outcome is
    /// appended to the shot's diagnostics so it stays visible in
    /// the detail view's record.
    private func savePrintToPhotosLibrary(id: UUID, filename: String) {
        let url = store.url(for: filename)
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { [weak self] status in
            guard let self else { return }
            guard status == .authorized || status == .limited else {
                self.updateShot(id) {
                    $0.diagnostics = ($0.diagnostics ?? "") + "\nphotos: not saved (Photos access not granted)"
                }
                return
            }
            PHPhotoLibrary.shared().performChanges {
                PHAssetChangeRequest.creationRequestForAssetFromImage(atFileURL: url)
            } completionHandler: { success, error in
                self.updateShot(id) {
                    $0.diagnostics = ($0.diagnostics ?? "") + (success
                        ? "\nphotos: saved to library"
                        : "\nphotos: save failed (\(error?.localizedDescription ?? "unknown error"))")
                }
            }
        }
    }

    /// Compact fixed-point formatting for diagnostics factors.
    private static func formatFactor(_ value: Float) -> String {
        String(format: "%.3f", Double(value))
    }

    /// One-line description of a pixel buffer for diagnostics.
    static func describe(_ buffer: CVPixelBuffer) -> String {
        let format = CVPixelBufferGetPixelFormatType(buffer)
        let formatName: String
        switch format {
        case kCVPixelFormatType_64RGBAHalf: formatName = "64RGBAHalf"
        case kCVPixelFormatType_32BGRA: formatName = "32BGRA"
        case kCVPixelFormatType_32RGBA: formatName = "32RGBA"
        default: formatName = String(format: "0x%08x", format)
        }
        return "\(CVPixelBufferGetWidth(buffer))x\(CVPixelBufferGetHeight(buffer)) \(formatName) bpr=\(CVPixelBufferGetBytesPerRow(buffer))"
    }

    /// Writes a viewable PNG of a pipeline stage buffer. Linear buffers
    /// pass gamma < 1 to lift the scene into visibility; the print-ready
    /// developed buffer uses gamma 1 (values as-is).
    private func writeDebugPNG(from buffer: CVPixelBuffer, to url: URL, gamma: Double) -> Bool {
        var image = CIImage(cvPixelBuffer: buffer)
        if gamma != 1.0, let filter = CIFilter(name: "CIGammaAdjust") {
            filter.setValue(image, forKey: kCIInputImageKey)
            filter.setValue(gamma, forKey: "inputPower")
            guard let output = filter.outputImage else { return false }
            image = output
        }
        guard let cgImage = passthroughContext.createCGImage(
                image, from: image.extent, format: .RGBX8, colorSpace: nil),
              let data = UIImage(cgImage: cgImage).pngData() else { return false }
        return (try? data.write(to: url, options: .atomic)) != nil
    }

    /// Display-ready UIImage from an engine output buffer (the
    /// debug stage renders are already display-referred; no
    /// grading), for the layer panels the triptych composes.
    private func image(from buffer: CVPixelBuffer) -> UIImage? {
        let image = CIImage(cvPixelBuffer: buffer)
        guard let cgImage = passthroughContext.createCGImage(
            image, from: image.extent, format: .RGBX8, colorSpace: nil) else { return nil }
        return UIImage(cgImage: cgImage)
    }

    private func resolveEngine() -> FilmEngine? {
        if let engine { return engine }
        if engineUnavailable { return nil }
        let created = FilmEngine()
        if created == nil { engineUnavailable = true }
        engine = created
        return created
    }

    /// Bridge FilmEngine's async develop() onto the serial work queue.
    /// Safe here: this queue is a dedicated serial DispatchQueue, not a
    /// cooperative-pool thread, and nothing on the main actor ever
    /// blocks waiting for it.
    private func runEngine(_ engine: FilmEngine, buffer: CVPixelBuffer,
                           stock: FilmStock, seed: UInt32, inputIsSRGB: Bool,
                           shotID: UUID,
                           userSetContrast: Bool = false,
                           onAutoPrint: ((AutoPrintResult) -> Void)? = nil,
                           onDebugRender: ((FilmDebugRenderKind, CVPixelBuffer) -> Void)? = nil,
                           onHDRMaster: ((HDRMasterResult) -> Void)? = nil) -> CVPixelBuffer? {
        let semaphore = DispatchSemaphore(value: 0)
        var result: CVPixelBuffer?
        Task {
            result = await engine.develop(pixelBuffer: buffer, stock: stock,
                                          seed: seed, inputIsSRGB: inputIsSRGB,
                                          userSetContrast: userSetContrast,
                                          onAutoPrint: onAutoPrint,
                                          onDebugRender: onDebugRender,
                                          onHDRMaster: onHDRMaster) { [weak self] progress in
                self?.updateShot(shotID) {
                    if case .developing = $0.state {
                        $0.state = .developing(progress: progress)
                    }
                }
            }
            semaphore.signal()
        }
        semaphore.wait()
        return result
    }

    // MARK: Print finishing (rotate + crop)

    /// Center-crop a developed full-sensor print to the target aspect
    /// (the print crop). The input is already display-oriented (see the
    /// caller). Returns nil on any CoreImage failure; the caller then
    /// saves the uncropped print rather than losing the shot.
    private func makePrint(from buffer: CVPixelBuffer,
                           targetAspect: Double) -> CVPixelBuffer? {
        let image = CIImage(cvPixelBuffer: buffer)
        let frame = image.extent
        guard frame.width > 0, frame.height > 0, targetAspect > 0 else { return nil }

        let currentAspect = Double(frame.width / frame.height)
        var cropRect = frame
        if currentAspect > targetAspect {
            let width = CGFloat(Double(frame.height) * targetAspect)
            cropRect = CGRect(x: frame.minX + (frame.width - width) / 2, y: frame.minY,
                              width: width, height: frame.height)
        } else if currentAspect < targetAspect {
            let height = CGFloat(Double(frame.width) / targetAspect)
            cropRect = CGRect(x: frame.minX, y: frame.minY + (frame.height - height) / 2,
                              width: frame.width, height: height)
        }
        let integral = cropRect.integral
        // CIContext.render maps image-space coordinates onto the buffer,
        // so a cropped image whose extent starts at (168, 0) would draw
        // shifted, leaving the leading band unwritten (bug #1's white
        // half). Normalize the crop to origin (0, 0) before rendering.
        let cropped = image.cropped(to: integral)
            .transformed(by: CGAffineTransform(translationX: -integral.origin.x,
                                               y: -integral.origin.y))
        let outWidth = Int(integral.width)
        let outHeight = Int(integral.height)
        guard outWidth > 0, outHeight > 0,
              let output = makeHalfBuffer(width: outWidth, height: outHeight) else { return nil }
        passthroughContext.render(cropped, to: output)
        return output
    }

    private func makeHalfBuffer(width: Int, height: Int) -> CVPixelBuffer? {
        let attributes: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_64RGBAHalf,
            kCVPixelBufferWidthKey: width,
            kCVPixelBufferHeightKey: height,
            kCVPixelBufferMetalCompatibilityKey: true,
        ]
        var buffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(kCFAllocatorDefault, width, height,
                                         kCVPixelFormatType_64RGBAHalf,
                                         attributes as CFDictionary, &buffer)
        guard status == kCVReturnSuccess else { return nil }
        return buffer
    }

    private func writeJPEG(from buffer: CVPixelBuffer, to url: URL) -> Bool {
        let image = CIImage(cvPixelBuffer: buffer)
        // RGBX8: prints are opaque; an alpha-bearing CGImage makes
        // ImageIO warn (and double decode memory) for nothing.
        guard let cgImage = passthroughContext.createCGImage(
            image, from: image.extent, format: .RGBX8, colorSpace: nil) else { return false }
        guard let data = UIImage(cgImage: cgImage).jpegData(compressionQuality: 0.92) else { return false }
        return (try? data.write(to: url, options: .atomic)) != nil
    }

    // MARK: Store hops

    /// Fire-and-forget state update on the store (main actor).
    private func updateShot(_ id: UUID, _ mutate: @escaping (inout FilmShot) -> Void) {
        Task { @MainActor [store] in
            store.mutateShot(id: id, mutate)
        }
    }

    /// Synchronous main-actor hop. Only ever called from `workQueue`;
    /// the main actor never blocks on `workQueue`, so this cannot
    /// deadlock.
    private func onMainSync<T>(_ body: @escaping @MainActor () -> T) -> T {
        let semaphore = DispatchSemaphore(value: 0)
        var result: T!
        DispatchQueue.main.async {
            // We are on the main queue, so the main actor is isolated
            // here by construction.
            result = MainActor.assumeIsolated(body)
            semaphore.signal()
        }
        semaphore.wait()
        return result
    }

    // MARK: Static helpers

    /// File extension for a normal photo's delivered bytes, from
    /// the image source type: HEIC/HEIF deliveries keep `.heic`,
    /// everything else (JPEG in practice) gets `.jpg`. The bytes
    /// themselves are stored verbatim either way.
    static func normalPhotoExtension(for data: Data) -> String {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let type = CGImageSourceGetType(source) as String? else {
            return "jpg"
        }
        return (type == "public.heic" || type == "public.heif") ? "heic" : "jpg"
    }

    /// Pixel dimensions of an image file, read from its properties
    /// without decoding it.
    static func pixelDimensions(of url: URL) -> (width: Int, height: Int)? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int else {
            return nil
        }
        return (width, height)
    }

    /// EXIF orientation (1...8) from RAW/DNG bytes; 1 when absent.
    static func exifOrientation(in data: Data) -> Int32 {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any],
              let raw = properties[kCGImagePropertyOrientation as String] as? NSNumber else {
            return 1
        }
        return raw.int32Value
    }

    /// 32BGRA pixel buffer from a UIImage (companion fallback path).
    static func pixelBuffer(from image: UIImage) -> CVPixelBuffer? {
        guard let cgImage = image.cgImage else { return nil }
        let width = cgImage.width
        let height = cgImage.height
        let attributes: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
            kCVPixelBufferCGImageCompatibilityKey: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey: true,
            kCVPixelBufferMetalCompatibilityKey: true,
        ]
        var buffer: CVPixelBuffer?
        guard CVPixelBufferCreate(kCFAllocatorDefault, width, height,
                                  kCVPixelFormatType_32BGRA,
                                  attributes as CFDictionary, &buffer) == kCVReturnSuccess,
              let buffer else { return nil }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let base = CVPixelBufferGetBaseAddress(buffer),
              let context = CGContext(data: base, width: width, height: height,
                                      bitsPerComponent: 8,
                                      bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                                        | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
        return buffer
    }

    static func downscaled(_ image: UIImage, maxDimension: CGFloat) -> UIImage? {
        let size = image.size
        let longest = max(size.width, size.height)
        guard longest > maxDimension, longest > 0 else { return image }
        let scale = maxDimension / longest
        let target = CGSize(width: size.width * scale, height: size.height * scale)
        let renderer = UIGraphicsImageRenderer(size: target)
        return renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: target))
        }
    }

    /// Compose the three dye-layer panels into one labelled
    /// triptych - C | M | Y (engine layers 2 | 1 | 0) - panels
    /// side by side at a common height, each with its dye letter
    /// on a dark chip at the top-left. The panels arrive already
    /// slimmed to <=1600 px by the develop path, so the triptych
    /// is born share-sized per panel; the share builder slims the
    /// composed image once more as a whole.
    static func composeLayerTriptych(panels: [Int: UIImage]) -> UIImage? {
        let order: [(layer: Int, label: String)] = [(2, "C"), (1, "M"), (0, "Y")]
        let images = order.compactMap { panels[$0.layer] }
        guard images.count == 3 else { return nil }
        let height = images.map(\.size.height).min() ?? 0
        guard height > 0 else { return nil }
        let widths = images.map { $0.size.width * height / $0.size.height }
        let size = CGSize(width: widths.reduce(0, +), height: height)
        let renderer = UIGraphicsImageRenderer(size: size)
        return renderer.image { _ in
            var x: CGFloat = 0
            for (index, image) in images.enumerated() {
                let width = widths[index]
                image.draw(in: CGRect(x: x, y: 0, width: width, height: height))
                let label = order[index].label as NSString
                let chip = CGRect(x: x + 10, y: 10, width: 54, height: 54)
                UIColor.black.withAlphaComponent(0.55).setFill()
                UIBezierPath(roundedRect: chip, cornerRadius: 10).fill()
                let attributes: [NSAttributedString.Key: Any] = [
                    .font: UIFont.boldSystemFont(ofSize: 34),
                    .foregroundColor: UIColor.white,
                ]
                let textSize = label.size(withAttributes: attributes)
                label.draw(at: CGPoint(x: chip.midX - textSize.width / 2,
                                       y: chip.midY - textSize.height / 2),
                           withAttributes: attributes)
                x += width
            }
        }
    }
}

/// Collects one development's dev-data pass 2 stage renders. The
/// engine hands renders over on the develop task while
/// `DevelopmentQueue.develop` runs; the box is read after the
/// engine returns (the runEngine semaphore orders the two sides).
private final class DebugRenderBox {
    var negativeFilename: String?
    var cleanFilename: String?
    var halationFilename: String?
    /// Slimmed layer panels by engine layer index (0, 1, 2).
    var layerPanels: [Int: UIImage] = [:]
}

/// Collects one development's HDR master result. Same hand-off
/// pattern as DebugRenderBox: the engine delivers it on the
/// develop task, the queue reads it after the engine returns.
private final class HDRResultBox {
    var result: HDRMasterResult?
}
