//
//  HistogramSampler.swift
//  Instagen
//
//  Bins the camera feed into RGB histograms for the
//  viewfinder's live histogram. Attached to its own video
//  data output in CameraEngine; the output's connection
//  stays disabled until the toggle turns it on, so an off
//  histogram costs nothing. Sampling is stride-based
//  (every 8th pixel of every 8th row - tens of thousands
//  of samples per frame, statistically plenty) and
//  throttled to ~8 Hz: a histogram is a slow signal. It
//  reads the raw feed, never the print preview - it is
//  the exposure truth the manual controls are set by.
//

import AVFoundation
import CoreVideo

final class HistogramSampler: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    let queue = DispatchQueue(label: "film.histogram")
    var onBins: (([Float], [Float], [Float]) -> Void)?
    var isEnabled = false

    private var lastSampleAt: CFAbsoluteTime = 0

    func captureOutput(_ output: AVCaptureOutput,
                       didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        guard isEnabled else { return }
        let now = CFAbsoluteTimeGetCurrent()
        guard now - lastSampleAt >= 0.12 else { return }
        lastSampleAt = now
        guard let buffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }

        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return }
        let width = CVPixelBufferGetWidth(buffer)
        let height = CVPixelBufferGetHeight(buffer)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)

        var red = [Float](repeating: 0, count: 64)
        var green = [Float](repeating: 0, count: 64)
        var blue = [Float](repeating: 0, count: 64)
        let bytes = base.assumingMemoryBound(to: UInt8.self)
        let stride = 8
        var row = 0
        while row < height {
            let rowBase = bytes + row * bytesPerRow
            var col = 0
            while col < width {
                let pixel = rowBase + col * 4  // BGRA
                blue[Int(pixel[0]) >> 2] += 1
                green[Int(pixel[1]) >> 2] += 1
                red[Int(pixel[2]) >> 2] += 1
                col += stride
            }
            row += stride
        }

        // Normalise to the tallest bin across channels and
        // sqrt-scale, so small populations stay visible
        // instead of vanishing under one dominant peak.
        let peak = max(red.max() ?? 1, green.max() ?? 1, blue.max() ?? 1, 1)
        func normalized(_ bins: [Float]) -> [Float] {
            bins.map { sqrt($0 / peak) }
        }
        let (r, g, b) = (normalized(red), normalized(green), normalized(blue))
        DispatchQueue.main.async { [weak self] in
            self?.onBins?(r, g, b)
        }
    }
}
