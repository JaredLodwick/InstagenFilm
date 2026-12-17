//
//  ThumbnailLoader.swift
//  Instagen
//
//  Async thumbnail loading for gallery grid cells.
//  Uses standard SwiftUI patterns with PHCachingImageManager for Photos assets.
//  Remote thumbnails are persisted to a disk cache so they survive app restarts.
//

import Photos
import UIKit
import AVFoundation
import CommonCrypto

/// Describes where to load a thumbnail from
enum ThumbnailSource: Hashable {
    case localPath(String)          // Local file path
    case remoteURL(URL)             // Remote URL
    case photosAsset(String)        // PHAsset localIdentifier
    case cachedImage(UIImage)       // Already loaded (for Instagen jobs with pre-fetched images)
    case placeholder                // Use placeholder

    // Hashable conformance for cachedImage (compare by pointer)
    func hash(into hasher: inout Hasher) {
        switch self {
        case .localPath(let path):
            hasher.combine("localPath")
            hasher.combine(path)
        case .remoteURL(let url):
            hasher.combine("remoteURL")
            hasher.combine(url)
        case .photosAsset(let id):
            hasher.combine("photosAsset")
            hasher.combine(id)
        case .cachedImage(let image):
            hasher.combine("cachedImage")
            hasher.combine(ObjectIdentifier(image))
        case .placeholder:
            hasher.combine("placeholder")
        }
    }

    static func == (lhs: ThumbnailSource, rhs: ThumbnailSource) -> Bool {
        switch (lhs, rhs) {
        case (.localPath(let a), .localPath(let b)): return a == b
        case (.remoteURL(let a), .remoteURL(let b)): return a == b
        case (.photosAsset(let a), .photosAsset(let b)): return a == b
        case (.cachedImage(let a), .cachedImage(let b)): return a === b
        case (.placeholder, .placeholder): return true
        default: return false
        }
    }
}

/// Shared actor for async thumbnail loading with automatic caching
actor ThumbnailLoader {
    static let shared = ThumbnailLoader()

    private let imageManager = PHCachingImageManager()

    // In-memory cache for loaded thumbnails
    nonisolated(unsafe) let cache = NSCache<NSString, UIImage>()

    // Disk cache directory for remote thumbnails
    private let diskCacheDir: URL?

    init() {
        // Limit cache to ~50MB (rough estimate: 50 images at ~1MB each)
        cache.countLimit = 100
        cache.totalCostLimit = 50 * 1024 * 1024

        // Set up disk cache directory in Caches (system can purge under storage pressure)
        if let cachesDir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first {
            let dir = cachesDir.appendingPathComponent("ThumbnailDiskCache", isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            self.diskCacheDir = dir
        } else {
            self.diskCacheDir = nil
        }
    }

    /// Load a thumbnail for the given source at the specified size
    func loadThumbnail(for source: ThumbnailSource, size: CGSize) async -> UIImage? {
        let cacheKey = cacheKey(for: source, size: size)

        // Check in-memory cache first
        if let cached = cache.object(forKey: cacheKey as NSString) {
            return cached
        }

        // Load based on source type
        let image: UIImage?
        switch source {
        case .localPath(let path):
            image = await loadFromLocalPath(path, size: size)

        case .remoteURL(let url):
            // Check disk cache before downloading
            if let diskCached = loadFromDiskCache(key: cacheKey) {
                // Populate in-memory cache and return
                let cost = Int(diskCached.size.width * diskCached.size.height * 4)
                cache.setObject(diskCached, forKey: cacheKey as NSString, cost: cost)
                return diskCached
            }
            image = await loadFromRemoteURL(url, size: size)
            // Save to disk cache for future launches
            if let image {
                saveToDiskCache(image: image, key: cacheKey)
            }

        case .photosAsset(let identifier):
            image = await loadFromPhotos(identifier: identifier, size: size)

        case .cachedImage(let img):
            // Already have it - just return (optionally downscale if needed)
            return img

        case .placeholder:
            return nil
        }

        // Cache the result in memory
        if let image = image {
            let cost = Int(image.size.width * image.size.height * 4) // Rough bytes estimate
            cache.setObject(image, forKey: cacheKey as NSString, cost: cost)
        }

        return image
    }

    /// Clear the thumbnail cache (both in-memory and disk)
    func clearCache() {
        cache.removeAllObjects()
        if let dir = diskCacheDir {
            try? FileManager.default.removeItem(at: dir)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
    }

    /// Get a cached thumbnail if available (non-async, returns immediately)
    /// Useful for hero transitions where we want the already-loaded image without waiting
    nonisolated func getCachedThumbnail(for source: ThumbnailSource, size: CGSize) -> UIImage? {
        // For cached images, return directly
        if case .cachedImage(let img) = source {
            return img
        }

        let key = cacheKeySync(for: source, size: size)
        return cache.object(forKey: key as NSString)
    }

    /// Synchronous cache key generation (for nonisolated access)
    nonisolated private func cacheKeySync(for source: ThumbnailSource, size: CGSize) -> String {
        let sizeKey = "\(Int(size.width))x\(Int(size.height))"
        switch source {
        case .localPath(let path):
            return "local:\(path):\(sizeKey)"
        case .remoteURL(let url):
            return "remote:\(url.absoluteString):\(sizeKey)"
        case .photosAsset(let id):
            return "photos:\(id):\(sizeKey)"
        case .cachedImage(let img):
            return "cached:\(ObjectIdentifier(img)):\(sizeKey)"
        case .placeholder:
            return "placeholder:\(sizeKey)"
        }
    }

    // MARK: - Disk Cache

    /// Convert a cache key to a safe filename using SHA-256 hash
    private func diskCacheFilename(for key: String) -> String {
        let data = Data(key.utf8)
        var hash = [UInt8](repeating: 0, count: Int(CC_SHA256_DIGEST_LENGTH))
        data.withUnsafeBytes { buffer in
            _ = CC_SHA256(buffer.baseAddress, CC_LONG(buffer.count), &hash)
        }
        return hash.map { String(format: "%02x", $0) }.joined() + ".jpg"
    }

    private func loadFromDiskCache(key: String) -> UIImage? {
        guard let dir = diskCacheDir else { return nil }
        let fileURL = dir.appendingPathComponent(diskCacheFilename(for: key))
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return nil }
        return UIImage(contentsOfFile: fileURL.path)
    }

    private func saveToDiskCache(image: UIImage, key: String) {
        guard let dir = diskCacheDir else { return }
        guard let data = image.jpegData(compressionQuality: 0.85) else { return }
        let fileURL = dir.appendingPathComponent(diskCacheFilename(for: key))
        try? data.write(to: fileURL, options: .atomic)
    }

    // MARK: - Private Loading Methods

    private func cacheKey(for source: ThumbnailSource, size: CGSize) -> String {
        let sizeKey = "\(Int(size.width))x\(Int(size.height))"
        switch source {
        case .localPath(let path):
            return "local:\(path):\(sizeKey)"
        case .remoteURL(let url):
            return "remote:\(url.absoluteString):\(sizeKey)"
        case .photosAsset(let id):
            return "photos:\(id):\(sizeKey)"
        case .cachedImage(let img):
            return "cached:\(ObjectIdentifier(img)):\(sizeKey)"
        case .placeholder:
            return "placeholder:\(sizeKey)"
        }
    }

    private func loadFromLocalPath(_ path: String, size: CGSize) async -> UIImage? {
        // Check if it's a video file (need to extract frame)
        let lowercased = path.lowercased()
        if lowercased.hasSuffix(".mp4") || lowercased.hasSuffix(".mov") || lowercased.hasSuffix(".m4v") {
            return await extractVideoThumbnail(from: URL(fileURLWithPath: path), size: size)
        }

        // Image file - load and downscale
        guard let original = UIImage(contentsOfFile: path) else { return nil }
        return await downscale(original, to: size)
    }

    private func loadFromRemoteURL(_ url: URL, size: CGSize) async -> UIImage? {
        // Check if it's a video URL
        let lowercased = url.absoluteString.lowercased()
        if lowercased.contains(".mp4") || lowercased.contains(".mov") || lowercased.contains(".m4v") {
            return await extractVideoThumbnail(from: url, size: size)
        }

        // Image URL - download and downscale
        do {
            let (data, _) = try await URLSession.shared.data(from: url)
            guard let original = UIImage(data: data) else {
                return nil
            }
            return await downscale(original, to: size)
        } catch {
            AppLogger.shared.log(.error, "Cache", "Error loading remote URL: \(error)")
            return nil
        }
    }

    private func loadFromPhotos(identifier: String, size: CGSize) async -> UIImage? {
        guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [identifier], options: nil).firstObject else {
            return nil
        }

        let imageManagerRef = self.imageManager

        return await withCheckedContinuation { continuation in
            var hasResumed = false
            var degradedImage: UIImage?

            let options = PHImageRequestOptions()
            options.deliveryMode = .opportunistic
            options.resizeMode = .fast
            options.isNetworkAccessAllowed = false
            options.isSynchronous = false

            imageManagerRef.requestImage(
                for: asset,
                targetSize: size,
                contentMode: .aspectFill,
                options: options
            ) { image, info in
                guard !hasResumed else { return }

                let isDegraded = (info?[PHImageResultIsDegradedKey] as? Bool) ?? false

                if isDegraded {
                    // Store degraded image, wait for high quality
                    degradedImage = image
                    // Schedule fallback to return degraded if high-quality doesn't arrive
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                        guard !hasResumed else { return }
                        hasResumed = true
                        continuation.resume(returning: degradedImage)
                    }
                } else {
                    // Got high-quality image (or final result)
                    hasResumed = true
                    continuation.resume(returning: image ?? degradedImage)
                }
            }
        }
    }

    private func extractVideoThumbnail(from url: URL, size: CGSize) async -> UIImage? {
        let asset = AVURLAsset(url: url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = size

        let time = CMTime(seconds: 0, preferredTimescale: 600)

        do {
            if #available(iOS 16.0, *) {
                let (cgImage, _) = try await generator.image(at: time)
                return UIImage(cgImage: cgImage)
            } else {
                if let cgImage = try? generator.copyCGImage(at: time, actualTime: nil) {
                    return UIImage(cgImage: cgImage)
                }
            }
        } catch {
            return nil
        }
        return nil
    }

    private func downscale(_ image: UIImage, to targetSize: CGSize) async -> UIImage {
        // Use UIKit's efficient thumbnail generation
        if #available(iOS 15.0, *) {
            return image.preparingThumbnail(of: targetSize) ?? image
        } else {
            // Fallback for older iOS
            let renderer = UIGraphicsImageRenderer(size: targetSize)
            return renderer.image { _ in
                image.draw(in: CGRect(origin: .zero, size: targetSize))
            }
        }
    }
}
