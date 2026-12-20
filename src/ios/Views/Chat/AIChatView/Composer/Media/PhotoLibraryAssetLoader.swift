//
//  PhotoLibraryAssetLoader.swift
//  Psyche - Photos framework asset loading for composer attachments
//
//  Loads raw image bytes and exported video files for `PHAsset`s selected in
//  the custom photo-library sheet. All work is asynchronous and off the main
//  actor; iCloud-backed assets are downloaded on demand because every request
//  opts into `isNetworkAccessAllowed`.
//

import AVFoundation
import Foundation
import Photos
import UniformTypeIdentifiers

/// Resumes a checked continuation at most once. Photos / AVFoundation may call
/// result handlers more than once (degraded then final, cancellation after
/// progress), so the gate drops stale callbacks instead of trapping.
final class LoaderContinuationGate<T> {
    private let lock = NSLock()
    private var finished = false
    private var continuation: CheckedContinuation<T, Never>?

    init(_ continuation: CheckedContinuation<T, Never>) {
        self.continuation = continuation
    }

    func finish(_ value: T) {
        lock.lock()
        guard !finished else {
            lock.unlock()
            return
        }
        finished = true
        let pending = continuation
        continuation = nil
        lock.unlock()
        pending?.resume(returning: value)
    }
}

struct PhotoLibraryImagePayload {
    let data: Data
    let fileExtension: String?
}

enum PhotoLibraryAssetLoader {
    private static let exportDirectoryName = "PsychePhotoExports"

    /// Loads the original image bytes (orientation metadata included) plus a
    /// filename extension inferred from the asset UTI when available.
    static func loadImagePayload(for asset: PHAsset) async -> PhotoLibraryImagePayload? {
        guard asset.mediaType == .image else { return nil }
        let options = PHImageRequestOptions()
        options.isNetworkAccessAllowed = true
        options.deliveryMode = .highQualityFormat
        options.resizeMode = .none
        options.version = .current
        options.isSynchronous = false

        return await withCheckedContinuation { (continuation: CheckedContinuation<PhotoLibraryImagePayload?, Never>) in
            let gate = LoaderContinuationGate(continuation)
            PHImageManager.default().requestImageDataAndOrientation(for: asset, options: options) { data, dataUTI, _, info in
                if let degraded = info?[PHImageResultIsDegradedKey] as? Bool, degraded { return }
                if let cancelled = info?[PHImageCancelledKey] as? Bool, cancelled {
                    gate.finish(nil)
                    return
                }
                if info?[PHImageErrorKey] != nil {
                    gate.finish(nil)
                    return
                }
                guard let data, !data.isEmpty else {
                    gate.finish(nil)
                    return
                }
                let fileExtension = dataUTI.flatMap { UTType($0)?.preferredFilenameExtension }
                gate.finish(PhotoLibraryImagePayload(data: data, fileExtension: fileExtension))
            }
        }
    }

    /// Exports the asset's video resource to a fresh file in the app's
    /// temporary directory (streamed by `PHAssetResourceManager`, with iCloud
    /// downloads allowed). Returns nil on failure. Callers own the returned
    /// temporary file and should remove it once the video has been persisted.
    static func exportVideo(for asset: PHAsset) async -> URL? {
        guard asset.mediaType == .video else { return nil }
        let resources = PHAssetResource.assetResources(for: asset)
        guard let resource = resources.first(where: { $0.type == .fullSizeVideo })
            ?? resources.first(where: { $0.type == .video })
            ?? resources.first else {
            return nil
        }

        let fm = FileManager.default
        let directory = fm.temporaryDirectory.appendingPathComponent(exportDirectoryName, isDirectory: true)
        do {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            return nil
        }
        let ext = UTType(resource.uniformTypeIdentifier)?.preferredFilenameExtension ?? "mov"
        let destination = directory.appendingPathComponent("\(UUID().uuidString).\(ext)", isDirectory: false)

        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = true

        let succeeded: Bool = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            let gate = LoaderContinuationGate(continuation)
            PHAssetResourceManager.default().writeData(for: resource, toFile: destination, options: options) { error in
                gate.finish(error == nil)
            }
        }
        guard succeeded, fm.fileExists(atPath: destination.path) else {
            try? fm.removeItem(at: destination)
            return nil
        }
        return destination
    }

    /// Reads a video file's duration using the iOS 16 async AVAsset API.
    static func videoDuration(at url: URL) async -> TimeInterval? {
        let asset = AVURLAsset(url: url)
        guard let duration = try? await asset.load(.duration) else { return nil }
        let seconds = CMTimeGetSeconds(duration)
        guard seconds.isFinite, seconds >= 0 else { return nil }
        return seconds
    }
}
