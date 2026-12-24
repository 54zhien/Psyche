//
//  RoomMessageAttachmentsView.swift
//  Psyche - Attachment tiles for group-room message bubbles
//
//  Renders the `BotRoomAttachment` metadata stored on a `BotRoomMessage`:
//  image/video thumbnails (downsampled off the main actor, cached in
//  `PsycheMediaCache`), a play/duration badge for videos, and file rows with
//  a type icon, truncated name and size. Tapping any tile opens the shared
//  `AttachmentPreviewSheet` (QuickLook) over the message's attachment files.
//

import AVFoundation
import ImageIO
import SwiftUI
import UIKit

struct RoomMessageAttachmentsView: View {
    let attachments: [BotRoomAttachment]
    var alignment: HorizontalAlignment = .trailing
    var messageID: String?

    @State private var previewContext: RoomAttachmentPreviewContext?

    private static let maxVisibleMediaTiles = 4
    private static let singleTileSize: CGFloat = 196
    private static let gridTileSize: CGFloat = 108
    private static let gridSpacing: CGFloat = PsycheSpacing.xsPlus

    private var mediaItems: [BotRoomAttachment] {
        attachments.filter { $0.kind == .image || $0.kind == .video }
    }

    private var fileItems: [BotRoomAttachment] {
        attachments.filter { $0.kind == .file }
    }

    private var visibleMedia: [BotRoomAttachment] {
        Array(mediaItems.prefix(Self.maxVisibleMediaTiles))
    }

    private var hiddenMediaCount: Int {
        max(0, mediaItems.count - Self.maxVisibleMediaTiles)
    }

    private var mediaRows: [[BotRoomAttachment]] {
        stride(from: 0, to: visibleMedia.count, by: 2).map { start in
            Array(visibleMedia[start..<min(start + 2, visibleMedia.count)])
        }
    }

    var body: some View {
        VStack(alignment: alignment, spacing: Self.gridSpacing) {
            if !mediaItems.isEmpty {
                mediaGrid
            }
            if !fileItems.isEmpty {
                VStack(alignment: alignment, spacing: Self.gridSpacing) {
                    ForEach(fileItems) { attachment in
                        Button {
                            openPreview(attachment)
                        } label: {
                            RoomAttachmentFileRow(attachment: attachment)
                        }
                        .buttonStyle(PsychePressableButtonStyle())
                        .sendDestination(messageID, part: .file(index(of: attachment)))
                        .accessibilityLabel(Text("Preview attachment: \(displayName(for: attachment))"))
                    }
                }
            }
        }
        .sheet(item: $previewContext) { context in
            AttachmentPreviewSheet(
                attachments: context.attachments,
                initialID: context.initialID,
                onDone: { previewContext = nil }
            )
        }
    }

    private func index(of attachment: BotRoomAttachment) -> Int {
        attachments.firstIndex { $0.id == attachment.id } ?? -1
    }

    // MARK: - Media Grid

    @ViewBuilder
    private var mediaGrid: some View {
        if visibleMedia.count == 1, let only = visibleMedia.first {
            mediaTile(only, size: Self.singleTileSize, hiddenCount: hiddenMediaCount)
        } else {
            VStack(alignment: alignment, spacing: Self.gridSpacing) {
                ForEach(Array(mediaRows.enumerated()), id: \.offset) { _, row in
                    HStack(spacing: Self.gridSpacing) {
                        ForEach(row) { attachment in
                            let isLastVisible = attachment.id == visibleMedia.last?.id
                            mediaTile(
                                attachment,
                                size: Self.gridTileSize,
                                hiddenCount: isLastVisible ? hiddenMediaCount : 0
                            )
                        }
                    }
                }
            }
        }
    }

    private func mediaTile(
        _ attachment: BotRoomAttachment,
        size: CGFloat,
        hiddenCount: Int
    ) -> some View {
        let corner = RoundedRectangle(cornerRadius: PsycheRadius.control, style: .continuous)
        return Button {
            openPreview(attachment)
        } label: {
            ZStack {
                RoomAttachmentThumbnailView(attachment: attachment, size: size)
                if attachment.kind == .video {
                    videoBadge(for: attachment)
                }
                if hiddenCount > 0 {
                    ZStack {
                        Color.black.opacity(0.52)
                        Text(verbatim: "+\(hiddenCount)")
                            .font(PsycheTypography.titleMedium)
                            .foregroundStyle(.white)
                    }
                }
            }
            .frame(width: size, height: size)
            .clipShape(corner)
            .contentShape(corner)
            .overlay {
                corner
                    .strokeBorder(PsycheColors.borderLight, lineWidth: PsycheSpacing.px)
                    .allowsHitTesting(false)
            }
        }
        .buttonStyle(PsychePressableButtonStyle())
        .sendDestination(messageID, part: .file(index(of: attachment)))
        .accessibilityLabel(Text("Preview attachment: \(displayName(for: attachment))"))
    }

    private func videoBadge(for attachment: BotRoomAttachment) -> some View {
        VStack {
            Spacer(minLength: 0)
            HStack(alignment: .center, spacing: PsycheSpacing.xs) {
                PsycheIconView(.play, size: 11)
                    .foregroundStyle(.white)
                    .frame(width: 22, height: 22)
                    .background(Circle().fill(Color.black.opacity(0.55)))
                Spacer(minLength: 0)
                if let duration = attachment.duration, duration > 0, duration.isFinite {
                    Text(verbatim: MediaDurationFormatter.string(from: duration))
                        .font(PsycheTypography.labelSmall)
                        .foregroundStyle(.white)
                        .padding(.horizontal, PsycheSpacing.xsPlus)
                        .padding(.vertical, PsycheSpacing.xxs)
                        .background(Capsule().fill(Color.black.opacity(0.55)))
                }
            }
            .padding(PsycheSpacing.xsPlus)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    // MARK: - Preview

    private func displayName(for attachment: BotRoomAttachment) -> String {
        let trimmed = attachment.fileName.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? AppLocalized("File") : trimmed
    }

    private func inputKind(for kind: BotRoomAttachmentKind) -> InputAttachment.Kind {
        switch kind {
        case .image: return .image
        case .video: return .video
        case .file: return .document
        }
    }

    private func openPreview(_ attachment: BotRoomAttachment) {
        var inputs: [InputAttachment] = []
        var tappedID: UUID?
        for item in attachments {
            let url = BotRoomAttachmentStorage.fileURL(for: item)
            guard FileManager.default.fileExists(atPath: url.path) else { continue }
            let previewID = UUID(uuidString: item.id) ?? UUID()
            inputs.append(InputAttachment(
                id: previewID,
                fileName: displayName(for: item),
                cacheURL: url,
                kind: inputKind(for: item.kind),
                loadState: .ready
            ))
            if item.id == attachment.id {
                tappedID = previewID
            }
        }
        guard let tappedID, !inputs.isEmpty else { return }
        previewContext = RoomAttachmentPreviewContext(attachments: inputs, initialID: tappedID)
    }
}

private struct RoomAttachmentPreviewContext: Identifiable {
    let id = UUID()
    let attachments: [InputAttachment]
    let initialID: UUID
}

// MARK: - Thumbnail

private struct RoomAttachmentThumbnailView: View {
    let attachment: BotRoomAttachment
    let size: CGFloat

    @State private var image: UIImage?
    @State private var loadedRelativePath: String?

    private var displayImage: UIImage? {
        loadedRelativePath == attachment.relativePath ? image : nil
    }

    var body: some View {
        ZStack {
            if let displayImage {
                Image(uiImage: displayImage)
                    .resizable()
                    .scaledToFill()
            } else {
                PsycheColors.bgSecondary
                PsycheIconView(
                    systemName: attachment.kind == .video ? "play.fill" : "photo",
                    size: 22
                )
                .foregroundStyle(PsycheColors.iconSecondary)
            }
        }
        .frame(width: size, height: size)
        .clipped()
        .accessibilityHidden(true)
        .task(id: attachment.relativePath) {
            await loadIfNeeded()
        }
    }

    @MainActor
    private func loadIfNeeded() async {
        let relativePath = attachment.relativePath
        if loadedRelativePath == relativePath, image != nil { return }
        let key = RoomAttachmentThumbnailLoader.cacheKey(for: attachment)
        if let cached = PsycheMediaCache.shared.thumbnail(for: key) {
            image = cached
            loadedRelativePath = relativePath
            return
        }
        let maxPixelSize = max(160, size * UIScreen.main.scale)
        let attachment = self.attachment
        let loaded = await Task.detached(priority: .userInitiated) { () -> UIImage? in
            RoomAttachmentThumbnailLoader.loadThumbnail(for: attachment, maxPixelSize: maxPixelSize)
        }.value
        guard !Task.isCancelled else { return }
        if let loaded {
            image = loaded
            loadedRelativePath = relativePath
        }
    }
}

private enum RoomAttachmentThumbnailLoader {
    static func cacheKey(for attachment: BotRoomAttachment) -> String {
        "room-attachment:\(attachment.relativePath)"
    }

    static func loadThumbnail(for attachment: BotRoomAttachment, maxPixelSize: CGFloat) -> UIImage? {
        let key = cacheKey(for: attachment)
        if let cached = PsycheMediaCache.shared.thumbnail(for: key) {
            return cached
        }
        let url = BotRoomAttachmentStorage.fileURL(for: attachment)
        let image: UIImage?
        switch attachment.kind {
        case .image:
            image = downsampleImage(at: url, maxPixelSize: maxPixelSize)
        case .video:
            image = videoThumbnail(at: url, maxPixelSize: maxPixelSize)
        case .file:
            image = nil
        }
        if let image {
            PsycheMediaCache.shared.setThumbnail(image, for: key)
        }
        return image
    }

    private static func downsampleImage(at url: URL, maxPixelSize: CGFloat) -> UIImage? {
        let sourceOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions as CFDictionary) else {
            return UIImage(contentsOfFile: url.path)
        }
        let thumbnailOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnailOptions as CFDictionary) else {
            return UIImage(contentsOfFile: url.path)
        }
        return UIImage(cgImage: cgImage)
    }

    private static func videoThumbnail(at url: URL, maxPixelSize: CGFloat) -> UIImage? {
        let asset = AVURLAsset(url: url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maxPixelSize, height: maxPixelSize)
        guard let cgImage = try? generator.copyCGImage(at: .zero, actualTime: nil) else {
            return nil
        }
        return UIImage(cgImage: cgImage)
    }
}

// MARK: - File Row

private struct RoomAttachmentFileRow: View {
    let attachment: BotRoomAttachment

    private var displayName: String {
        let trimmed = attachment.fileName.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? AppLocalized("File") : trimmed
    }

    private var byteCountText: String? {
        guard attachment.fileSize > 0 else { return nil }
        return ByteCountFormatter.string(fromByteCount: attachment.fileSize, countStyle: .file)
    }

    var body: some View {
        HStack(alignment: .center, spacing: PsycheSpacing.sm) {
            PsycheFileTypeIconView(fileName: attachment.fileName, size: 26)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: PsycheSpacing.xxs) {
                Text(verbatim: displayName)
                    .font(PsycheTypography.labelLarge)
                    .foregroundStyle(PsycheColors.textPrimary)
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .multilineTextAlignment(.leading)
                if let byteCountText {
                    Text(verbatim: byteCountText)
                        .font(PsycheTypography.labelSmall)
                        .foregroundStyle(PsycheColors.textSecondary)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, PsycheSpacing.smPlus)
        .padding(.vertical, PsycheSpacing.sm)
        .frame(maxWidth: 232, alignment: .leading)
        .background(
            PsycheColors.bgUserBubble,
            in: RoundedRectangle(cornerRadius: PsycheRadius.control, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: PsycheRadius.control, style: .continuous)
                .strokeBorder(PsycheColors.borderLight, lineWidth: PsycheSpacing.px)
                .allowsHitTesting(false)
        }
    }
}
