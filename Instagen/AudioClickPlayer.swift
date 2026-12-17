// AudioClickPlayer.swift
//
// Simplified audio feedback system using a single click sound effect.
// Previously loaded 12 different audio files; now uses just one for better performance.
//
import Foundation
import AVFoundation
import UIKit // For NSDataAsset

final class AudioClickPlayer: NSObject, AVAudioPlayerDelegate {
    static let shared = AudioClickPlayer()

    // Simplified to use a single click sound
    private let subdirectory = "assets"
    private let fileName = "click"
    private let fileExtension = "wav"

    private var prepared = false
    private var clipData: Data?
    private var activePlayers: Set<AVAudioPlayer> = []
    private let lock = NSLock()

    // Call once at app start (we also lazy-prepare on first play as a fallback)
    func prepare() async {
        guard !prepared else { return }
        do {
            try configureSession()
        } catch {
            AppLogger.shared.log(message: "AudioClickPlayer session config failed: \(error.localizedDescription)")
        }

        let loaded = loadClip()
        lock.withLock {
            clipData = loaded
            prepared = true
        }

        AppLogger.shared.log(message: "AudioClickPlayer prepared: \(loaded != nil ? "success" : "failed")")
    }

    // Fire-and-forget; safe to call frequently
    func playRandomClick(volume: Float = 1.0) {
        // Lazy prepare if needed (synchronous, best-effort)
        let isPrepared: Bool = lock.withLock { prepared }
        if !isPrepared {
            let loaded = loadClip()
            lock.withLock {
                clipData = loaded
                prepared = true
            }
            AppLogger.shared.log(message: "AudioClickPlayer lazy-prepared: \(loaded != nil ? "success" : "failed")")
        }

        guard let data = lock.withLock({ clipData }) else { return }

        do {
            let player = try AVAudioPlayer(data: data)
            player.volume = volume
            player.delegate = self
            player.prepareToPlay()

            lock.withLock {
                _ = activePlayers.insert(player)
            }

            player.play()
        } catch {
            AppLogger.shared.log(message: "AudioClickPlayer failed to create player: \(error.localizedDescription)")
        }
    }

    // MARK: - Loading helper

    private func loadClip() -> Data? {
        // 0) The film fork's shutter sound ships as the "shutter" data
        // asset (shutter.wav); it is the capture click.
        if let asset = NSDataAsset(name: "shutter") {
            AppLogger.shared.log(message: "AudioClickPlayer loaded shutter asset.")
            return asset.data
        }

        // 1) Try Data asset first
        if let asset = NSDataAsset(name: fileName) {
            AppLogger.shared.log(message: "AudioClickPlayer loaded from asset catalog.")
            return asset.data
        }

        // 2) Try bundle subdirectory
        let bundle = Bundle.main
        if let path = bundle.path(forResource: fileName, ofType: fileExtension, inDirectory: subdirectory),
           let data = try? Data(contentsOf: URL(fileURLWithPath: path)) {
            AppLogger.shared.log(message: "AudioClickPlayer loaded from subdirectory.")
            return data
        }

        // 3) Fallback: scan entire bundle (covers yellow groups where path isn’t preserved)
        let allWavs = bundle.paths(forResourcesOfType: fileExtension, inDirectory: nil)
        let matches = allWavs.filter { URL(fileURLWithPath: $0).lastPathComponent.lowercased().hasPrefix(fileName) }
            .sorted()
        if !matches.isEmpty {
            AppLogger.shared.log(message: "AudioClickPlayer bundle scan found \(matches.count) matching files: \(matches.map { URL(fileURLWithPath: $0).lastPathComponent }.joined(separator: ", "))")
            return matches.prefix(1).compactMap { try? Data(contentsOf: URL(fileURLWithPath: $0)) }.first
        } else {
            let sample = allWavs.prefix(10).map { URL(fileURLWithPath: $0).lastPathComponent }
            AppLogger.shared.log(message: "AudioClickPlayer bundle scan found 0 matching files. Sample WAVs in bundle: \(sample)")
            if let resURL = bundle.resourceURL {
                AppLogger.shared.log(message: "Bundle resourceURL: \(resURL.path)")
            }
            return nil
        }
    }

    // MARK: - AVAudioPlayerDelegate
    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        lock.withLock {
            _ = activePlayers.remove(player)
        }
    }

    func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        lock.withLock {
            _ = activePlayers.remove(player)
        }
        if let error {
            AppLogger.shared.log(message: "AudioClickPlayer decode error: \(error.localizedDescription)")
        }
    }

    // MARK: - Session
    private func configureSession() throws {
        let session = AVAudioSession.sharedInstance()
        // .ambient respects the Silent switch and mixes with other audio
        try session.setCategory(.ambient, mode: .default, options: [.mixWithOthers])
        try session.setActive(true, options: [])
    }
}
