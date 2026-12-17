//
//  InstagenFilmApp.swift
//  InstagenFilm
//
//  Slim app entry for the film-simulation fork. Replaces the @main
//  app struct + root view that lived inside the old auth file (see
//  REMOVALS.md §3): no auth state, no onboarding gate, no AI-consent
//  modal, no SwiftData model container (the template model had no
//  other consumer). The app opens straight into the camera.
//
//  The roll store and development lab are created first; the lab is
//  injected into the CameraOrchestrator (PHASE3-NOTES §1), and both are
//  also provided as environment objects for the roll UI.
//

import SwiftUI
import UIKit

// `cameraSessionReady` is load-bearing camera plumbing (CameraEngine's
// prepare flow posts it; the app observes it to start the session). It
// lived in the old auth file next to the account-suspension name; only
// this name is salvaged - the suspension name dies with auth. See
// REMOVALS.md §3.
extension Notification.Name {
    static let cameraSessionReady = Notification.Name("cameraSessionReady")
}

/// Slim replacement for the original app delegate. Of its three jobs,
/// two died with the backend (background-URLSession events for the
/// upload service, APNs registration for the notification service). The
/// one load-bearing piece is the orientation lock, kept here in
/// behavior: portrait everywhere, EXCEPT while the roll's shot detail
/// viewer is open - it widens the lock so a landscape print can be
/// viewed with the phone turned, and restores portrait when it closes
/// (Jared's request, 2026-12-17).
final class FilmAppDelegate: NSObject, UIApplicationDelegate {
    /// The app's current orientation allowance, widened and restored
    /// by OrientationGate as the shot detail viewer opens and closes.
    static var orientationLock: UIInterfaceOrientationMask = .portrait

    func application(_ application: UIApplication,
                     supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        return Self.orientationLock
    }
}

/// Sets the app-wide orientation allowance and asks every window
/// scene's root controller to re-evaluate immediately, so a phone
/// already held sideways rotates without waiting for the next
/// presentation or dismissal.
enum OrientationGate {
    static func set(_ mask: UIInterfaceOrientationMask) {
        FilmAppDelegate.orientationLock = mask
        for scene in UIApplication.shared.connectedScenes {
            guard let windowScene = scene as? UIWindowScene else { continue }
            windowScene.keyWindow?.rootViewController?
                .setNeedsUpdateOfSupportedInterfaceOrientations()
        }
    }
}

@main
struct InstagenFilmApp: App {
    @UIApplicationDelegateAdaptor(FilmAppDelegate.self) var appDelegate

    // One shared orchestrator for the whole app, created up front so the
    // camera can be prewarmed - the old root view's pattern, minus the gating.
    @StateObject private var camera: CameraOrchestrator

    // The film roll: shot store + serial development lab.
    @StateObject private var rollStore: FilmRollStore
    @StateObject private var lab: DevelopmentQueue

    // Global lab settings (viewfinder Lab Controls sheet), snapshotted
    // onto every capture by the lab.
    @StateObject private var labSettings: FilmLabSettings

    init() {
        let roll = FilmRollStore()
        let settings = FilmLabSettings()
        let lab = DevelopmentQueue(store: roll, settings: settings)
        _rollStore = StateObject(wrappedValue: roll)
        _lab = StateObject(wrappedValue: lab)
        _labSettings = StateObject(wrappedValue: settings)
        _camera = StateObject(wrappedValue: CameraOrchestrator(lab: lab))
    }

    var body: some Scene {
        WindowGroup {
            ContentView(camera: camera)
                .preferredColorScheme(.dark) // Matches the original app's forced dark mode
                .environmentObject(rollStore)
                .environmentObject(lab)
                .environmentObject(labSettings)
                .task {
                    // Prepare the shutter click (audio session + clip) so
                    // the first capture sounds instantly.
                    await AudioClickPlayer.shared.prepare()
                    await camera.prewarm()
                    // Re-enqueue anything left queued/developing by a
                    // previous run (development is background work; the
                    // camera never waits on it).
                    lab.resume()
                }
                // The old root view started/stopped the session from this
                // notification based on auth/onboarding visibility. The
                // fork has exactly one screen, always visible once
                // ContentView exists, so "ready" always means "start".
                .onReceive(NotificationCenter.default.publisher(for: .cameraSessionReady)) { _ in
                    camera.startSession()
                }
        }
    }
}
