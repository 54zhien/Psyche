//
//  RoomDraftAttachments.swift
//  Psyche - Draft attachments for the group-room composer
//
//  The room composer stages picked files in `Caches/RoomDraftAttachments`
//  while the user is composing, mirroring the main chat's composer cache. At
//  send time `RoomDraftAttachmentImporter.persist` copies the ready drafts into
//  `BotRoomAttachmentStorage` (Application Support, one folder per room) so
//  they survive cache purges and can be handed to member Bots. Unsent drafts
//  and the cache copies are removed when the message is sent or the room is
//  left.
//

import Foundation
import ImageIO
import Photos
import UIKit
import UniformTypeIdentifiers

// MARK: - Importer

/// Stateless file work for room attachments. Async methods run off the main
/// actor (`nonisolated` async), so none of the image decoding or file copying
/// blocks the UI.
enum RoomDraftAttachmentImporter {
    private static let draftDirectoryName = "RoomDraftAttachments"

    private static let knownImageExtensions: Set<String> = [
        "jpg", "jpeg", "png", "gif", "webp", "heic", "heif", "bmp", "tif", "tiff"
    ]
    private static let videoExtensions: Set<String> = [
        "mp4", "mov", "m4v", "avi", "mkv"
    ]

    static var draftDirectoryURL: URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return caches.appendingPathComponent(draftDirectoryName, isDirectory: true)
    }

    // MARK: Draft Cache Cleanup

    /// Removes one draft cache file. Ignores anything outside the draft
    /// directory (loading placeholders use `/dev/null` as their dummy URL).
    static func removeDraftFile(at url: URL) {
        let directory = draftDirectoryURL.standardizedFileURL.path
        let path = url.standardizedFileURL.path
        guard path.hasPrefix(directory + "/") else { return }
        try? FileManager.default.removeItem(at: url)
    }

    static func removeDraftFiles(_ attachments: [InputAttachment]) {
        for attachment in attachments {
            removeDraftFile(at: attachment.cacheURL)
        }
    }

    // MARK: Photo Library

    /// Loads one selected `PHAsset` into the room draft cache. The returned
    /// attachment keeps `id` so the composer can replace its loading
    /// placeholder in place; failures come back as `.failed` with the same id.
    static func loadPhotoLibraryAsset(_ asset: PHAsset, id: UUID) async -> InputAttachment {
        let originalName = PHAssetResource.assetResources(for: asset).first?.originalFilename
        let originalDate = asset.creationDate

        if asset.mediaType == .video {
            guard let exportedURL = await PhotoLibraryAssetLoader.exportVideo(for: asset) else {
                return failedPlaceholder(id: id, kind: .video, fileName: originalName ?? "")
            }
            defer { try? FileManager.default.removeItem(at: exportedURL) }
            let fallbackExt = exportedURL.pathExtension.isEmpty ? "mov" : exportedURL.pathExtension
            let fallbackName = "video_\(UUID().uuidString.prefix(8)).\(fallbackExt.lowercased())"
            let displayName = preferredDisplayName(
                originalName,
                fallback: fallbackName,
                matchingExtension: fallbackExt
            )
            guard let stored = await storeDraftFile(
                from: exportedURL,
                displayName: displayName,
                kind: .video,
                originalDate: originalDate,
                id: id
            ) else {
                return failedPlaceholder(id: id, kind: .video, fileName: displayName)
            }
            return stored
        }

        guard let payload = await PhotoLibraryAssetLoader.loadImagePayload(for: asset) else {
            return failedPlaceholder(id: id, kind: .image, fileName: originalName ?? "")
        }
        let ext = normalizedImageExtension(payload.fileExtension, data: payload.data)
        let fallbackName = "photo_\(UUID().uuidString.prefix(8)).\(ext)"
        let displayName = preferredDisplayName(
            originalName,
            fallback: fallbackName,
            matchingExtension: ext
        )
        guard let stored = await writeImageData(
            payload.data,
            fileExtension: ext,
            displayName: displayName,
            originalDate: originalDate,
            id: id
        ) else {
            return failedPlaceholder(id: id, kind: .image, fileName: displayName)
        }
        return stored
    }

    // MARK: Camera / Files

    /// Writes JPEG bytes from the camera sheet into the draft cache. Runs off
    /// the main actor so encoding/writing never stalls the live preview.
    static func storeImageData(
        _ data: Data,
        fileExtension: String? = nil,
        displayName: String? = nil,
        originalDate: Date? = nil
    ) async -> InputAttachment? {
        let ext = normalizedImageExtension(fileExtension, data: data)
        let fallback = "photo_\(UUID().uuidString.prefix(8)).\(ext)"
        let name = preferredDisplayName(displayName, fallback: fallback, matchingExtension: ext)
        return await writeImageData(
            data,
            fileExtension: ext,
            displayName: name,
            originalDate: originalDate,
            id: UUID()
        )
    }

    /// Copies a document picked in Files into the draft cache. Starts and
    /// stops its own security-scoped access; returns nil on any copy failure.
    static func importFile(from url: URL) async -> InputAttachment? {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }

        let fm = FileManager.default
        let directory = draftDirectoryURL
        do {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            return nil
        }

        let rawName = url.lastPathComponent.trimmingCharacters(in: .whitespacesAndNewlines)
        let displayName = rawName.isEmpty ? "file" : String(rawName.prefix(180))
        let ext = (displayName as NSString).pathExtension.lowercased()
        let safeExt = ext.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.contains($0) }) ? ext : ""
        let cacheName = safeExt.isEmpty
            ? "file_\(UUID().uuidString.prefix(8))"
            : "file_\(UUID().uuidString.prefix(8)).\(safeExt)"
        let destination = directory.appendingPathComponent(cacheName, isDirectory: false)
        do {
            try? fm.removeItem(at: destination)
            try fm.copyItem(at: url, to: destination)
        } catch {
            return nil
        }

        let kind = classifyKind(fileURL: destination, fileName: displayName)
        return InputAttachment(
            id: UUID(),
            fileName: displayName,
            cacheURL: destination,
            kind: kind,
            loadState: .ready
        )
    }

    // MARK: Persistence

    struct CopyFailure: LocalizedError {
        let name: String
        var errorDescription: String? { AppLocalized("Couldn't save attachment: \(name)") }
    }

    /// Keep the originals until the message and the complete selection are committed.
    static func persist(
        _ attachments: [InputAttachment],
        roomId: String
    ) async throws -> [BotRoomAttachment] {
        let fm = FileManager.default
        var persisted: [BotRoomAttachment] = []
        persisted.reserveCapacity(attachments.count)

        var finished = false
        defer { if !finished { BotRoomAttachmentStorage.removeFiles(persisted) } }
        for attachment in attachments {
            let sourceURL = attachment.cacheURL
            guard attachment.loadState == .ready, fm.fileExists(atPath: sourceURL.path) else {
                throw CopyFailure(name: displayName(for: attachment))
            }
            let kind = roomKind(for: attachment.kind)
            let fileName = displayName(for: attachment)
            let mimeType = mimeType(forFileName: fileName)
            var width: Int?
            var height: Int?
            var duration: Double?

            switch kind {
            case .image:
                if let size = imagePixelSize(at: sourceURL) {
                    width = size.width
                    height = size.height
                }
            case .video:
                if let seconds = await PhotoLibraryAssetLoader.videoDuration(at: sourceURL), seconds > 0 {
                    duration = seconds
                }
            case .file:
                break
            }

            guard let saved = try? BotRoomAttachmentStorage.persist(
                sourceURL: sourceURL,
                roomId: roomId,
                kind: kind,
                fileName: fileName,
                mimeType: mimeType,
                width: width,
                height: height,
                duration: duration
            ) else {
                throw CopyFailure(name: fileName)
            }
            persisted.append(saved)
        }
        finished = true
        return persisted
    }

    // MARK: Private Helpers

    private static func writeImageData(
        _ data: Data,
        fileExtension: String,
        displayName: String,
        originalDate: Date?,
        id: UUID
    ) async -> InputAttachment? {
        let fm = FileManager.default
        let directory = draftDirectoryURL
        let cacheName = "img_\(UUID().uuidString.prefix(8)).\(fileExtension)"
        let url = directory.appendingPathComponent(cacheName, isDirectory: false)
        do {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
            applyDates(originalDate, to: url)
            return InputAttachment(
                id: id,
                fileName: displayName,
                cacheURL: url,
                kind: .image,
                loadState: .ready
            )
        } catch {
            try? fm.removeItem(at: url)
            return nil
        }
    }

    private static func storeDraftFile(
        from sourceURL: URL,
        displayName: String,
        kind: InputAttachment.Kind,
        originalDate: Date?,
        id: UUID
    ) async -> InputAttachment? {
        let fm = FileManager.default
        let directory = draftDirectoryURL
        let rawExt = sourceURL.pathExtension.lowercased()
        let ext = rawExt.isEmpty ? (kind == .video ? "mov" : "dat") : rawExt
        let prefix = kind == .video ? "video" : "file"
        let cacheName = "\(prefix)_\(UUID().uuidString.prefix(8)).\(ext)"
        let destination = directory.appendingPathComponent(cacheName, isDirectory: false)
        do {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
            try? fm.removeItem(at: destination)
            try fm.copyItem(at: sourceURL, to: destination)
            applyDates(originalDate, to: destination)
            return InputAttachment(
                id: id,
                fileName: displayName,
                cacheURL: destination,
                kind: kind,
                loadState: .ready
            )
        } catch {
            try? fm.removeItem(at: destination)
            return nil
        }
    }

    private static func applyDates(_ date: Date?, to url: URL) {
        guard let date else { return }
        try? FileManager.default.setAttributes(
            [.creationDate: date, .modificationDate: date],
            ofItemAtPath: url.path
        )
    }

    static func failedPlaceholder(id: UUID, kind: InputAttachment.Kind, fileName: String) -> InputAttachment {
        InputAttachment(
            id: id,
            fileName: fileName,
            cacheURL: URL(fileURLWithPath: "/dev/null"),
            kind: kind,
            loadState: .failed
        )
    }

    private static func preferredDisplayName(
        _ rawName: String?,
        fallback: String,
        matchingExtension fileExtension: String
    ) -> String {
        let trimmed = (rawName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != ".", trimmed != ".." else { return fallback }
        let raw = String(trimmed.prefix(180))
        let ns = raw as NSString
        let stem = ns.deletingPathExtension
        let existingExt = ns.pathExtension.lowercased()
        let ext = fileExtension.lowercased()
        guard !stem.isEmpty else { return fallback }
        if existingExt == ext || equivalentExtensions(existingExt, ext) {
            return raw
        }
        return ext.isEmpty ? stem : "\(stem).\(ext)"
    }

    private static func equivalentExtensions(_ lhs: String, _ rhs: String) -> Bool {
        let groups: [Set<String>] = [
            ["jpg", "jpeg"],
            ["tif", "tiff"],
            ["heic", "heif"]
        ]
        return groups.contains { $0.contains(lhs) && $0.contains(rhs) }
    }

    private static func normalizedImageExtension(_ raw: String?, data: Data) -> String {
        if let candidate = raw?.lowercased(), knownImageExtensions.contains(candidate) {
            return candidate
        }
        return sniffedImageExtension(data) ?? "bin"
    }

    private static func sniffedImageExtension(_ data: Data) -> String? {
        let bytes = [UInt8](data.prefix(16))
        guard bytes.count >= 4 else { return nil }
        if bytes[0] == 0xFF, bytes[1] == 0xD8, bytes[2] == 0xFF { return "jpg" }
        if bytes[0] == 0x89, bytes[1] == 0x50, bytes[2] == 0x4E, bytes[3] == 0x47 { return "png" }
        if bytes[0] == 0x47, bytes[1] == 0x49, bytes[2] == 0x46, bytes[3] == 0x38 { return "gif" }
        if bytes.count >= 6,
           bytes[0] == 0x42, bytes[1] == 0x4D { return "bmp" }
        if bytes[0] == 0x49, bytes[1] == 0x49, bytes[2] == 0x2A, bytes[3] == 0x00 { return "tiff" }
        if bytes[0] == 0x4D, bytes[1] == 0x4D, bytes[2] == 0x00, bytes[3] == 0x2A { return "tiff" }
        return nil
    }

    private static func classifyKind(fileURL: URL, fileName: String) -> InputAttachment.Kind {
        let ext = (fileName as NSString).pathExtension.lowercased()
        if knownImageExtensions.contains(ext) { return .image }
        if videoExtensions.contains(ext) { return .video }

        if let contentType = try? fileURL.resourceValues(forKeys: [.contentTypeKey]).contentType {
            if contentType.conforms(to: .image) { return .image }
            if contentType.conforms(to: .movie) || contentType.conforms(to: .video) { return .video }
        }
        if ext.isEmpty, let handle = try? FileHandle(forReadingFrom: fileURL) {
            defer { try? handle.close() }
            if let head = try? handle.read(upToCount: 16),
               sniffedImageExtension(head) != nil {
                return .image
            }
        }
        return .document
    }

    private static func roomKind(for kind: InputAttachment.Kind) -> BotRoomAttachmentKind {
        switch kind {
        case .image: return .image
        case .video: return .video
        case .document: return .file
        }
    }

    private static func displayName(for attachment: InputAttachment) -> String {
        let trimmed = attachment.fileName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty, trimmed != ".", trimmed != ".." {
            return String(trimmed.prefix(180))
        }
        switch attachment.kind {
        case .image: return "image.jpg"
        case .video: return "video.mov"
        case .document: return "file"
        }
    }

    private static func mimeType(forFileName fileName: String) -> String {
        let ext = (fileName as NSString).pathExtension
        if !ext.isEmpty,
           let type = UTType(filenameExtension: ext),
           let mime = type.preferredMIMEType {
            return mime
        }
        return BotRoomAttachmentStorage.mimeType(forFileName: fileName)
    }

    /// Reads the pixel dimensions from an image file without decoding its
    /// pixels. EXIF orientations 5–8 rotate by 90°, so width/height are swapped
    /// to report the displayed size.
    private static func imagePixelSize(at url: URL) -> (width: Int, height: Int)? {
        let sourceOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions as CFDictionary),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let rawWidth = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let rawHeight = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
              rawWidth > 0, rawHeight > 0 else {
            return nil
        }
        let orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        if (5...8).contains(orientation) {
            return (rawHeight, rawWidth)
        }
        return (rawWidth, rawHeight)
    }
}

// MARK: - Draft Store

/// Main-actor owner of the room composer's in-progress attachments. Mirrors
/// the placeholder lifecycle of the main chat: photo-library picks append
/// `.loading` chips in selection order and resolve each in place (`.ready` or
/// `.failed`) as its bytes arrive. `BotRoomChatView` observes the published
/// list for the chips and send gating.
@MainActor
final class RoomDraftAttachmentStore: ObservableObject {
    @Published private(set) var attachments: [InputAttachment] = []

    var hasLoadingAttachments: Bool {
        attachments.contains { $0.loadState == .loading }
    }

    var hasReadyAttachments: Bool {
        attachments.contains { $0.loadState == .ready }
    }

    var readyAttachments: [InputAttachment] {
        attachments.filter { $0.loadState == .ready }
    }

    /// Appends loading placeholders for `assets` immediately, then loads them
    /// concurrently off the main actor and replaces each placeholder in place
    /// so the selection order is preserved.
    func importPhotoLibraryAssets(_ assets: [PHAsset]) {
        guard !assets.isEmpty else { return }
        struct PhotoImportEntry {
            let id: UUID
            let asset: PHAsset
        }
        let entries: [PhotoImportEntry] = assets.map { asset in
            PhotoImportEntry(id: UUID(), asset: asset)
        }
        let placeholders: [InputAttachment] = entries.map { entry in
            let kind: InputAttachment.Kind = entry.asset.mediaType == .video ? .video : .image
            return InputAttachment.loadingPlaceholder(id: entry.id, kind: kind)
        }
        attachments.append(contentsOf: placeholders)

        Task { @MainActor [weak self] in
            await withTaskGroup(of: (UUID, InputAttachment).self) { group in
                for entry in entries {
                    group.addTask {
                        let resolved = await RoomDraftAttachmentImporter.loadPhotoLibraryAsset(
                            entry.asset,
                            id: entry.id
                        )
                        return (entry.id, resolved)
                    }
                }
                for await (id, resolved) in group {
                    guard let self else {
                        RoomDraftAttachmentImporter.removeDraftFile(at: resolved.cacheURL)
                        continue
                    }
                    if let index = self.attachments.firstIndex(where: { $0.id == id }) {
                        self.attachments[index] = resolved
                    } else {
                        // The chip was removed (or the draft cleared) while the
                        // asset was still loading — discard the late result.
                        RoomDraftAttachmentImporter.removeDraftFile(at: resolved.cacheURL)
                    }
                }
            }
        }
    }

    /// Copies Files-app documents into the draft cache one at a time,
    /// preserving picker order. The copies and security-scoped access run off
    /// the main actor; only the `attachments` append hops back here.
    func importFiles(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        let entries = urls.map { (UUID(), $0) }
        attachments.append(contentsOf: entries.map { InputAttachment.loadingPlaceholder(id: $0.0, kind: .document) })
        Task { @MainActor [weak self] in
            for (id, url) in entries {
                let imported = await RoomDraftAttachmentImporter.importFile(from: url)
                guard let self, let index = self.attachments.firstIndex(where: { $0.id == id }) else {
                    if let imported { RoomDraftAttachmentImporter.removeDraftFile(at: imported.cacheURL) }
                    continue
                }
                self.attachments[index] = imported ?? RoomDraftAttachmentImporter.failedPlaceholder(
                    id: id, kind: .document, fileName: url.lastPathComponent)
                if imported == nil {
                    PsycheToast.show(AppLocalized("Couldn't save attachment: \(url.lastPathComponent)"),
                                     duration: 2.4, systemImage: "exclamationmark.triangle.fill")
                }
            }
        }
    }

    /// Downsample/encode the camera capture on the main actor (must match the
    /// main chat’s JPEG path). Reserve a chip before the asynchronous file write.
    func addCameraPhoto(_ image: UIImage, originalDate: Date = Date()) {
        let id = UUID()
        guard let data = AIChatViewModel.downsampledCameraJPEG(image) else {
            attachments.append(RoomDraftAttachmentImporter.failedPlaceholder(id: id, kind: .image, fileName: "photo.jpg"))
            PsycheToast.show(
                AppLocalized("Couldn't add the photo."),
                duration: 2.2,
                systemImage: "exclamationmark.triangle.fill"
            )
            return
        }
        attachments.append(InputAttachment.loadingPlaceholder(id: id, kind: .image))
        Task { @MainActor [weak self] in
            let stored = await RoomDraftAttachmentImporter.storeImageData(
                data,
                fileExtension: "jpg",
                originalDate: originalDate
            )
            guard let self, let index = self.attachments.firstIndex(where: { $0.id == id }) else {
                if let stored {
                    RoomDraftAttachmentImporter.removeDraftFile(at: stored.cacheURL)
                }
                return
            }
            if let stored {
                self.attachments[index] = stored
            } else {
                self.attachments[index] = RoomDraftAttachmentImporter.failedPlaceholder(
                    id: id, kind: .image, fileName: "photo.jpg")
                PsycheToast.show(
                    AppLocalized("Couldn't add the photo."),
                    duration: 2.2,
                    systemImage: "exclamationmark.triangle.fill"
                )
            }
        }
    }

    /// Removes one draft chip and its cache file.
    func remove(_ attachment: InputAttachment) {
        attachments.removeAll { $0.id == attachment.id }
        RoomDraftAttachmentImporter.removeDraftFile(at: attachment.cacheURL)
    }

    /// Empties the draft list for sending without deleting its cache files —
    /// the caller persists them first, then calls `removeDraftFiles`.
    func restoreUnsent(_ drafts: [InputAttachment]) {
        attachments.insert(contentsOf: drafts, at: 0)
    }

    func takeAllForSend() -> [InputAttachment] {
        let all = attachments
        attachments.removeAll()
        return all
    }

    /// Discards unsent drafts and deletes their cache files (leaving the room
    /// or tearing down the view).
    func cleanup() {
        let all = attachments
        attachments.removeAll()
        RoomDraftAttachmentImporter.removeDraftFiles(all)
    }
}
