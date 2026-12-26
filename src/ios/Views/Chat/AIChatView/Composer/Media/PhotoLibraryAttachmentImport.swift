//
//  PhotoLibraryAttachmentImport.swift
//  Psyche - feeds assets picked in the floating photo library into the chat composer
//
//  Mirrors the old PhotosPicker placeholder pipeline: insert one `.loading`
//  placeholder per selected asset in selection order, load a bounded batch
//  concurrently off the main actor, and resolve each placeholder in place as
//  its bytes arrive (success -> ready, failure -> failed). Send stays gated on
//  `hasLoadingAttachments` until every asset settles.
//

import Foundation
import Photos

extension AIChatViewModel {
    /// Imports the ordered selection from `PhotoLibraryFloatingSheet` into the
    /// composer. Images keep their original encoded bytes (HEIC/PNG/EXIF
    /// preserved). Videos move from an app-owned export into the cache.
    /// iCloud assets download on demand via `PhotoLibraryAssetLoader`.
    func importPhotoLibraryAssets(_ assets: [PHAsset]) {
        guard !assets.isEmpty else { return }
        struct PhotoImportJob {
            let placeholderID: UUID
            let asset: PHAsset
            let isVideo: Bool
            let originalDate: Date?
        }
        let kinds: [InputAttachment.Kind] = assets.map { asset in
            asset.mediaType == .video ? .video : .image
        }
        let placeholderIDs = addLoadingPlaceholders(kinds: kinds)
        let jobs: [PhotoImportJob] = zip(placeholderIDs, assets).map { placeholderID, asset in
            PhotoImportJob(
                placeholderID: placeholderID,
                asset: asset,
                isVideo: asset.mediaType == .video,
                originalDate: asset.creationDate
            )
        }
        let vm = self
        Task {
            await withTaskGroup(of: Void.self) { group in
                // Bound the number of original payloads waiting for disk I/O.
                // Each completion admits one more asset, even if another is
                // still downloading from iCloud.
                let maxConcurrentImports = 3
                var inFlight = 0
                for job in jobs {
                    if inFlight == maxConcurrentImports {
                        _ = await group.next()
                        inFlight -= 1
                    }
                    guard vm.attachments.contains(where: { $0.id == job.placeholderID }) else { continue }
                    inFlight += 1
                    group.addTask {
                        if job.isVideo {
                            guard let url = await PhotoLibraryAssetLoader.exportVideo(for: job.asset) else {
                                await vm.markPlaceholderFailed(id: job.placeholderID)
                                return
                            }
                            defer { try? FileManager.default.removeItem(at: url) }
                            await vm.finalizePickedAttachment(
                                id: job.placeholderID, source: .videoExport(url), originalDate: job.originalDate
                            )
                        } else {
                            guard let payload = await PhotoLibraryAssetLoader.loadImagePayload(for: job.asset) else {
                                await vm.markPlaceholderFailed(id: job.placeholderID)
                                return
                            }
                            await vm.finalizePickedAttachment(
                                id: job.placeholderID, source: .image(payload.data, fileExtension: payload.fileExtension),
                                originalDate: job.originalDate
                            )
                        }
                    }
                }
            }
        }
    }
}
