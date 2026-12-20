//
//  PhotoLibraryAttachmentImport.swift
//  Psyche - feeds assets picked in the floating photo library into the chat composer
//
//  Mirrors the old PhotosPicker placeholder pipeline: insert one `.loading`
//  placeholder per selected asset in selection order, load all assets
//  concurrently off the main actor, and resolve each placeholder in place as
//  its bytes arrive (success -> ready, failure -> failed). Send stays gated on
//  `hasLoadingAttachments` until every asset settles.
//

import Foundation
import Photos

extension AIChatViewModel {
    /// Imports the ordered selection from `PhotoLibraryFloatingSheet` into the
    /// composer. Images keep their original encoded bytes (HEIC/PNG/EXIF
    /// preserved); videos are exported to a temporary file, copied into the
    /// attachment cache by `finalizeVideoPlaceholder`, then the temp file is
    /// removed. iCloud assets download on demand via `PhotoLibraryAssetLoader`.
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
        // Local capture so the concurrent loaders only touch the main actor
        // through `MainActor.run` (same contract as the old PhotosPicker path).
        let vm = self

        Task {
            await withTaskGroup(of: Void.self) { group in
                for job in jobs {
                    group.addTask {
                        if job.isVideo {
                            guard let url = await PhotoLibraryAssetLoader.exportVideo(for: job.asset) else {
                                await MainActor.run { vm.markPlaceholderFailed(id: job.placeholderID) }
                                return
                            }
                            defer { try? FileManager.default.removeItem(at: url) }
                            await MainActor.run {
                                vm.finalizeVideoPlaceholder(
                                    id: job.placeholderID,
                                    from: url,
                                    originalDate: job.originalDate
                                )
                            }
                        } else {
                            guard let payload = await PhotoLibraryAssetLoader.loadImagePayload(for: job.asset) else {
                                await MainActor.run { vm.markPlaceholderFailed(id: job.placeholderID) }
                                return
                            }
                            await MainActor.run {
                                vm.finalizeImagePlaceholder(
                                    id: job.placeholderID,
                                    data: payload.data,
                                    fileExtension: payload.fileExtension,
                                    originalDate: job.originalDate
                                )
                            }
                        }
                    }
                }
            }
        }
    }
}
