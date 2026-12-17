//
//  ContentView.swift
//  InstagenFilm
//
//  The fork's single screen: the camera. The original ContentView also
//  hosted the job-gallery stack, the hero transition into the media
//  viewer, the redo preview cover, the survey alerts, the notification
//  deep-link handling and the scene-phase heartbeat/manifest sync -
//  all deleted with their systems (REMOVALS.md §2/§5). The film roll
//  is presented as a sheet from CameraScreen instead of a gallery swap.
//

import SwiftUI
import AVFoundation
import Combine
import UIKit
import CoreHaptics

@MainActor
struct ContentView: View {
    @ObservedObject var camera: CameraOrchestrator

    // Local mirror for the alert presentation to avoid cross-actor Binding
    @State private var isCameraDeniedAlertPresented: Bool = false

    init(camera: CameraOrchestrator) {
        self.camera = camera
    }

    var body: some View {
        CameraScreen(camera: camera)
            .ignoresSafeArea() // Full-bleed: allow content under notch/home indicator
            .logLifecycle("ContentView")
            .onAppear {
                camera.onAppear()
            }
            // Sync local alert state from the view model using a publisher to avoid cross-actor Binding
            .onReceive(camera.$showCameraDeniedAlert.removeDuplicates()) { newValue in
                isCameraDeniedAlertPresented = newValue
            }
            // Write changes back to the view model on the main actor
            .onChange(of: isCameraDeniedAlertPresented) { _, newValue in
                if newValue {
                    AppLogger.shared.log(.info, "Nav", "Camera denied alert presented")
                }
                Task { @MainActor in
                    camera.showCameraDeniedAlert = newValue
                }
            }
            .alert("Camera Access Needed", isPresented: $isCameraDeniedAlertPresented) {
                Button("Settings") {
                    AppLogger.shared.log(.info, "Nav", "Camera denied alert: user tapped Settings")
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                }
                Button("Cancel", role: .cancel) {
                    AppLogger.shared.log(.info, "Nav", "Camera denied alert: user tapped Cancel")
                }
            } message: {
                Text("Enable Camera access in Settings to use the camera.")
            }
    }
}
