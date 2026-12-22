//
//  NativeMediaImageCache.swift
//  Psyche
//

import AVFoundation
import Combine
import CoreText
import Photos
import SwiftUI
import UIKit

// MARK: - Media Extension Sets

let nativeImageExts: Set<String> = ["png", "jpg", "jpeg", "gif", "webp", "bmp", "tiff", "svg"]
let nativeVideoExts: Set<String> = ["mp4", "mov", "m4v", "avi", "mkv", "webm"]
let nativeAudioExts: Set<String> = ["mp3", "m4a", "wav", "aac", "ogg", "flac"]

// MARK: - Media Image Cache

final class NativeMediaImageCache {
    static let shared = NativeMediaImageCache()
    private let cache = NSCache<NSString, UIImage>()
    /// Persistent record of image pixel sizes, keyed by canonical source URL.
    private static let defaultsKey = "PsycheImageSizes_v1"
    private var sizes: [String: CGSize]
    private let sizesLock = NSLock()
    private init() {
        cache.countLimit = 50
        var loaded: [String: CGSize] = [:]
        if let raw = UserDefaults.standard.dictionary(forKey: Self.defaultsKey) as? [String: String] {
            for (k, v) in raw {
                let parts = v.split(separator: "x")
                if parts.count == 2,
                   let w = Double(parts[0]),
                   let h = Double(parts[1]) {
                    loaded[k] = CGSize(width: w, height: h)
                }
            }
        }
        self.sizes = loaded
    }

    func image(for key: String) -> UIImage? { cache.object(forKey: key as NSString) }
    func set(_ image: UIImage, for key: String) { cache.setObject(image, forKey: key as NSString) }

    // MARK: - [T-ios-failed-image-refetch-storm] Negative (failure) cache
    private var failedSources: [String: CFAbsoluteTime] = [:]
    private let failedLock = NSLock()
    /// How long a failed source stays suppressed before a retry is allowed.
    private let failureTTL: CFAbsoluteTime = 60

    /// True if `src` failed to load within the last `failureTTL` seconds.
    func isRecentlyFailed(_ src: String) -> Bool {
        failedLock.lock(); defer { failedLock.unlock() }
        guard let t = failedSources[src] else { return false }
        if CFAbsoluteTimeGetCurrent() - t > failureTTL {
            failedSources.removeValue(forKey: src)
            return false
        }
        return true
    }

    /// Record that `src` failed to produce an image (negative-cache it).
    func recordFailure(_ src: String) {
        failedLock.lock(); failedSources[src] = CFAbsoluteTimeGetCurrent(); failedLock.unlock()
    }

    /// Clear a source's failure record (call on a successful load so a URL that recovered is not suppressed
    /// by a stale entry).
    func clearFailure(_ src: String) {
        failedLock.lock(); failedSources.removeValue(forKey: src); failedLock.unlock()
    }

    /// Lookup the recorded pixel size for a source URL (canonical form, no fingerprint suffix).
    func size(forSource src: String) -> CGSize? {
        sizesLock.lock(); defer { sizesLock.unlock() }
        return sizes[src]
    }
    /// Record a source URL → pixel-size mapping.
    func recordSize(_ size: CGSize, forSource src: String) {
        sizesLock.lock()
        if sizes[src] == size {
            sizesLock.unlock()
            return
        }
        sizes[src] = size
        let snapshot = sizes
        sizesLock.unlock()
        let encoded: [String: String] = snapshot.mapValues { "\($0.width)x\($0.height)" }
        UserDefaults.standard.set(encoded, forKey: Self.defaultsKey)
    }
}

// MARK: - Downsample Helper

/// Downsample image data. maxPixelSize controls the longest edge in pixels.
func downsampleImageData(_ data: Data, maxPixelSize: CGFloat = 2048) -> UIImage? {
    let opts: [CFString: Any] = [kCGImageSourceShouldCache: false]
    guard let source = CGImageSourceCreateWithData(data as CFData, opts as CFDictionary) else { return nil }
    let downsampleOpts: [CFString: Any] = [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceShouldCacheImmediately: true,
        kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
    ]
    guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, downsampleOpts as CFDictionary) else {
        return UIImage(data: data)
    }
    return UIImage(cgImage: cg)
}

/// The `maxPixelSize` for decoding a chat-transcript image at DISPLAY size, computed from the header
/// dimensions in `data`.
func displayTargetPixels(for data: Data, screenScale: CGFloat) -> CGFloat {
    let widthTargetPx = 400.0 * max(screenScale, 1)
    let hardCap: CGFloat = 2048
    let opts = [kCGImageSourceShouldCache: false] as CFDictionary
    guard let src = CGImageSourceCreateWithData(data as CFData, opts),
          let props = CGImageSourceCopyPropertiesAtIndex(src, 0, opts) as? [CFString: Any],
          let w = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue,
          let h = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue,
          w > 0, h > 0 else {
        return hardCap
    }
    var dispW = w, dispH = h
    if let o = (props[kCGImagePropertyOrientation] as? NSNumber)?.uint32Value, (5...8).contains(o) {
        swap(&dispW, &dispH)
    }
    let aspect = dispH / dispW
    let longestForSharpWidth = aspect > 1 ? widthTargetPx * aspect : widthTargetPx
    return min(longestForSharpWidth, hardCap)
}
