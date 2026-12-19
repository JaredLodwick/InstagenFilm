//
//  SharedMotionService.swift
//  Instagen
//

import SwiftUI
import CoreMotion

/// Single shared motion service replacing all per-screen GyroAngleProvider and MotionManager instances.
/// Apple requires apps to use only ONE CMMotionManager; multiple instances degrade sensor data delivery.
///
/// Uses `@Observable` for fine-grained property tracking — views only re-render when
/// the specific properties they read actually change.
///
/// Lifecycle is reference-counted via `retain()` / `release()` so the sensor only
/// runs while at least one screen needs it.
@Observable
final class SharedMotionService {
    static let shared = SharedMotionService()

    // MARK: - Published properties (from GyroAngleProvider)

    var angleDegrees: Double = -22
    var physicalOrientation: UIDeviceOrientation = .portrait
    var pitch: Double = 0
    var roll: Double = 0

    /// Horizon angle in degrees, for the viewfinder level
    /// gauge: the angle a world-level line makes against the
    /// device's portrait frame - rotate a horizontal line by
    /// this and it stays parallel to the horizon. Derived
    /// from the gravity vector, so it is continuous through
    /// every orientation (no gimbal lock). Holds its last
    /// value while the device lies nearly flat, where the
    /// horizon is undefined.
    var horizonAngle: Double = 0

    // MARK: - Published properties (from MotionManager / GlassTypes)

    var tiltAngle: Double = 0.0

    // MARK: - Polling properties (read by shader views at 30fps, no SwiftUI invalidation)

    @ObservationIgnored var currentPitch: Double = 0
    @ObservationIgnored var currentRoll: Double = 0

    /// Ambient light scale factor (0.4–1.0) applied multiplicatively to highlight intensity.
    /// Bright environments → 1.0 (full highlights), dark → 0.4 (dimmed).
    @ObservationIgnored var ambientScale: Double = 1.0

    // MARK: - Private

    private let motion = CMMotionManager()
    private var retainCount = 0
    private var isActive = false

    // Ambient light tracking (driven by screen brightness, which reflects the ALS when auto-brightness is on)
    private var targetAmbientScale: Double = 1.0
    private var brightnessObserver: NSObjectProtocol?

    // Dead-zone filter for angleDegrees
    private let deadZone: Double = 0.5
    private var lastReportedAngle: Double = -22

    // Angle smoothing — unwrap ±180° boundary + cap angular velocity
    private var previousRawAngle: Double = -22
    private var smoothAngle: Double = -22
    private let maxDegreesPerTick: Double = 12  // ~360°/s at 30fps

    // Dead-zone filter for pitch/roll
    private let pitchRollDeadZone: Double = 0.008  // ~0.46 degrees in radians
    private var lastReportedPitch: Double = 0
    private var lastReportedRoll: Double = 0

    // Dead-zone filter for the horizon angle (tighter: the
    // level gauge reads every step)
    private var lastReportedHorizon: Double = 0

    // Dead-zone filter for tiltAngle
    private let tiltAngleDeadZone: Double = 0.3  // degrees
    private var lastReportedTiltAngle: Double = 0

    // Gravity-based orientation detection
    private let gravityThreshold: Double = 0.7
    private var lastOrientationChangeTime: Date = .distantPast
    private let orientationDebounce: TimeInterval = 0.15

    // App lifecycle observers
    private var backgroundObserver: NSObjectProtocol?
    private var foregroundObserver: NSObjectProtocol?

    private init() {}

    // MARK: - Ambient light

    /// Maps screen brightness (0–1) to the ambient highlight scale (0.4–1.0).
    /// Screen brightness tracks the ambient light sensor when auto-brightness is enabled.
    static func ambientScale(forBrightness brightness: Double) -> Double {
        0.4 + min(max(brightness, 0), 1) * 0.6
    }

    // MARK: - Lifecycle

    func retain() {
        retainCount += 1
        AppLogger.shared.log(.debug, "Motion", "retain() — refCount=\(retainCount)")
        if retainCount == 1 {
            start()
        }
    }

    func release() {
        retainCount = max(0, retainCount - 1)
        AppLogger.shared.log(.debug, "Motion", "release() — refCount=\(retainCount)")
        if retainCount == 0 {
            stop()
        }
    }

    // MARK: - Sensor control

    private func start() {
        guard !isActive, motion.isDeviceMotionAvailable else { return }
        isActive = true
        AppLogger.shared.log(.info, "Motion", "Sensor started")

        // Pause/resume with app lifecycle to prevent motion data accumulation while backgrounded
        backgroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            AppLogger.shared.log(.debug, "Motion", "Background pause")
            self?.pauseMotionUpdates()
        }
        foregroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.willEnterForegroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            AppLogger.shared.log(.debug, "Motion", "Foreground resume")
            self?.resumeMotionUpdates()
        }

        // Seed ambient scale from screen brightness
        let initialBrightness = Double((UIApplication.shared.connectedScenes.first as? UIWindowScene)?.screen.brightness ?? 0.5)
        targetAmbientScale = Self.ambientScale(forBrightness: initialBrightness)
        ambientScale = targetAmbientScale

        // Observe screen brightness changes (tracks ambient light sensor when auto-brightness is on)
        brightnessObserver = NotificationCenter.default.addObserver(
            forName: UIScreen.brightnessDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            self.targetAmbientScale = Self.ambientScale(forBrightness: Double((UIApplication.shared.connectedScenes.first as? UIWindowScene)?.screen.brightness ?? 0.5))
        }

        startMotionUpdates()
    }

    private func startMotionUpdates() {
        motion.deviceMotionUpdateInterval = 1.0 / 30.0
        motion.startDeviceMotionUpdates(to: .main) { [weak self] dm, _ in
            guard let self, let dm else { return }

            // Smooth ambient scale toward target (lerp 0.08/tick ≈ 0.5s settle at 30fps)
            let diff = self.targetAmbientScale - self.ambientScale
            if abs(diff) > 0.001 {
                self.ambientScale += diff * 0.08
            }

            // angleDegrees — same logic as GyroAngleProvider, with smoothing
            let yawDeg = dm.attitude.yaw * 180.0 / .pi
            let pitchDeg = dm.attitude.pitch * 180.0 / .pi
            let dynamic = yawDeg * 0.9 + pitchDeg * 0.1
            let rawAngle = -22 + dynamic

            // 1. Unwrap: take shortest path across ±180° boundary
            var delta = rawAngle - self.previousRawAngle
            if delta > 180 { delta -= 360 }
            if delta < -180 { delta += 360 }
            self.previousRawAngle = rawAngle

            // 2. Rate-limit: cap angular velocity to prevent visual snaps
            let clamped = max(-self.maxDegreesPerTick, min(delta, self.maxDegreesPerTick))
            self.smoothAngle += clamped

            let newAngle = self.smoothAngle

            if abs(newAngle - self.lastReportedAngle) > self.deadZone {
                self.lastReportedAngle = newAngle
                self.angleDegrees = newAngle
            }

            // Always update polling properties (read by shader TimelineViews)
            // Use gravity vector — continuous through all orientations, no gimbal lock.
            // gravity.y ≈ -sin(pitch), gravity.x ≈ sin(roll) for moderate tilts.
            // Negate gravity.y to match Euler pitch sign convention.
            self.currentPitch = -dm.gravity.y
            self.currentRoll = dm.gravity.x * 2.0

            // Dead-zone filtered pitch/roll — keep Euler angles for @Observable properties
            let newPitch = dm.attitude.pitch
            let newRoll = dm.attitude.roll
            if abs(newPitch - self.lastReportedPitch) > self.pitchRollDeadZone {
                self.lastReportedPitch = newPitch
                self.pitch = newPitch
            }
            if abs(newRoll - self.lastReportedRoll) > self.pitchRollDeadZone {
                self.lastReportedRoll = newRoll
                self.roll = newRoll
            }

            // Horizon angle for the viewfinder level, from
            // gravity's direction in the screen plane. Skipped
            // while the device is nearly flat (gravity mostly
            // along z): the horizon is undefined there, so the
            // gauge holds its last reading.
            if abs(dm.gravity.z) < 0.9 {
                let newHorizon = atan2(dm.gravity.x, -dm.gravity.y) * 180 / .pi
                if abs(newHorizon - self.lastReportedHorizon) > 0.2 {
                    self.lastReportedHorizon = newHorizon
                    self.horizonAngle = newHorizon
                }
            }

            // tiltAngle — same logic as MotionManager in GlassTypes, with dead-zone filter
            let newTiltAngle = atan2(dm.gravity.y, -dm.gravity.x) * 180 / .pi
            if abs(newTiltAngle - self.lastReportedTiltAngle) > self.tiltAngleDeadZone {
                self.lastReportedTiltAngle = newTiltAngle
                self.tiltAngle = newTiltAngle
            }

            // Physical orientation from gravity vector
            let g = dm.gravity
            let candidate: UIDeviceOrientation
            if abs(g.y) > abs(g.x) {
                if g.y < -self.gravityThreshold { candidate = .portrait }
                else if g.y > self.gravityThreshold { candidate = .portraitUpsideDown }
                else { candidate = self.physicalOrientation }
            } else {
                if g.x < -self.gravityThreshold { candidate = .landscapeLeft }
                else if g.x > self.gravityThreshold { candidate = .landscapeRight }
                else { candidate = self.physicalOrientation }
            }

            if candidate != self.physicalOrientation {
                let now = Date()
                if now.timeIntervalSince(self.lastOrientationChangeTime) >= self.orientationDebounce {
                    self.lastOrientationChangeTime = now
                    self.physicalOrientation = candidate
                }
            }
        }
    }

    private func pauseMotionUpdates() {
        motion.stopDeviceMotionUpdates()
    }

    private func resumeMotionUpdates() {
        guard isActive else { return }

        // Reset smoothing state so stale accumulated data doesn't cause animation bursts
        previousRawAngle = smoothAngle
        lastReportedAngle = smoothAngle

        startMotionUpdates()
    }

    private func stop() {
        guard isActive else { return }
        isActive = false
        motion.stopDeviceMotionUpdates()
        AppLogger.shared.log(.info, "Motion", "Sensor stopped")

        if let backgroundObserver {
            NotificationCenter.default.removeObserver(backgroundObserver)
            self.backgroundObserver = nil
        }
        if let foregroundObserver {
            NotificationCenter.default.removeObserver(foregroundObserver)
            self.foregroundObserver = nil
        }
        if let brightnessObserver {
            NotificationCenter.default.removeObserver(brightnessObserver)
            self.brightnessObserver = nil
        }
    }
}
