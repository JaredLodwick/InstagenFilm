//
//  AppLogger.swift
//  Instagen
//
//  Created by Assistant on 8/18/25.
//

// Logs are saved in a top-level 'Instagen' folder within the app's Documents directory.
// Each session log file is named using the format: MMddyyHHmmss_session.log
// (e.g., 081825183415_session.log), where the numbers represent month, day, year,
// hour, minute, and second at the session start.

import Foundation

enum LogLevel: String {
    case debug = "DEBUG"
    case info = "INFO"
    case warn = "WARN"
    case error = "ERROR"
}

final class AppLogger: @unchecked Sendable {
    nonisolated(unsafe) static let shared = AppLogger()
    private let logQueue = DispatchQueue(label: "logger.queue")
    nonisolated(unsafe) private var logFileURL: URL
    private let devLogFileURL: URL
    private let dateFormatter: DateFormatter

    private init() {
        let fileNameDateFormatter = DateFormatter()
        fileNameDateFormatter.dateFormat = "MMddyyHHmmss"
        let sessionTimestamp = fileNameDateFormatter.string(from: Date())
        let fileName = "\(sessionTimestamp)_session.log"
        let instagenDirectory = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Instagen", isDirectory: true)
        try? FileManager.default.createDirectory(at: instagenDirectory, withIntermediateDirectories: true)
        self.logFileURL = instagenDirectory.appendingPathComponent(fileName)

        // Developer log path (for easy access during development)
        let devLogsDirectory = URL(fileURLWithPath: "/Users/jared/Documents/Instagen/Instagen/logs", isDirectory: true)
        try? FileManager.default.createDirectory(at: devLogsDirectory, withIntermediateDirectories: true)
        self.devLogFileURL = devLogsDirectory.appendingPathComponent("dev_session.log")

        self.dateFormatter = DateFormatter()
        self.dateFormatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        log(message: "--- App Session Started ---")
    }

    nonisolated func log(message: String) {
        let timestamp = dateFormatter.string(from: Date())
        let entry = "[\(timestamp)] \(message)\n"
        logQueue.async {
            let files: [URL] = [self.logFileURL, self.devLogFileURL]
            for fileURL in files {
                if let data = entry.data(using: .utf8) {
                    if FileManager.default.fileExists(atPath: fileURL.path) {
                        if let handle = try? FileHandle(forWritingTo: fileURL) {
                            handle.seekToEndOfFile()
                            handle.write(data)
                            handle.closeFile()
                        }
                    } else {
                        try? data.write(to: fileURL)
                    }
                }
            }
        }
        #if DEBUG
        print(entry)
        #endif
    }

    nonisolated func log(_ level: LogLevel, _ category: String, _ message: String) {
        log(message: "[\(level.rawValue)] [\(category)] \(message)")
    }

    nonisolated func getLogFileURL() -> URL {
        logFileURL
    }
}
