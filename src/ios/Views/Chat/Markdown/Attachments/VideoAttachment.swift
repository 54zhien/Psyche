//
//  VideoAttachment.swift
//  Psyche
//

import AVFoundation
import Combine
import CoreText
import Photos
import SwiftUI
import UIKit

// MARK: - Video Attachment

/// Same contract as ImageAttachment: the detached thumbnail task reads entry data and hops to the main
/// actor for every write.
final class VideoAttachment: NSTextAttachment, @unchecked Sendable {
    let source: String
    let theme: SelectableMarkdownTheme
    private(set) var thumbnail: UIImage?
    private var isLoading = false
    private var resolvedURL: URL?
    var onLoad: (() -> Void)?

    init(source: String, theme: SelectableMarkdownTheme) {
        self.source = source
        self.theme = theme
        super.init(data: nil, ofType: nil)
        self.image = Self.transparentImage
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private static let transparentImage: UIImage = {
        UIGraphicsImageRenderer(size: CGSize(width: 1, height: 1)).image { _ in }
    }()

    private static let placeholderHeight: CGFloat = 200

    /// Last branch `attachmentBounds` answered from, so the log shows each TRANSITION (placeholder → probed
    /// → thumbnail) exactly once instead of once per TextKit probe.
    private var lastBoundsBranch: Int = -1

    override func attachmentBounds(for textContainer: NSTextContainer?, proposedLineFragment lineFrag: CGRect, glyphPosition position: CGPoint, characterIndex charIndex: Int) -> CGRect {
        let width = min(lineFrag.width, 400)
        if let thumb = thumbnail {
            let aspect = thumb.size.height / max(thumb.size.width, 1)
            let h = min(width * aspect, UIScreen.main.bounds.height / 2)
            logBoundsBranch(2, height: h + 24, aspect: aspect, width: width)
            return CGRect(x: 0, y: 0, width: lineFrag.width, height: h + 24)
        }
        if let known = NativeMediaImageCache.shared.size(forSource: source),
           known.width > 0 {
            let aspect = known.height / known.width
            let h = min(width * aspect, UIScreen.main.bounds.height / 2)
            logBoundsBranch(1, height: h + 24, aspect: aspect, width: width)
            return CGRect(x: 0, y: 0, width: lineFrag.width, height: h + 24)
        }
        if lineFrag.width < ImageAttachment.unconstrainedProbeWidth {
            Self.kickTrackProbe(source: source)
        }
        logBoundsBranch(0, height: Self.placeholderHeight, aspect: 0, width: width)
        return CGRect(x: 0, y: 0, width: lineFrag.width, height: Self.placeholderHeight)
    }

    /// See `ImageAttachment.kickHeaderProbe` - same once-per-source, off-the-layout-pass contract, reading
    /// video track metadata instead of an image header.
    private static let probeKickedLock = NSLock()
    private static var probeKicked: Set<String> = []

    private static func kickTrackProbe(source: String) {
        guard NativeMediaImageCache.shared.size(forSource: source) == nil else { return }
        probeKickedLock.lock()
        let alreadyKicked = !probeKicked.insert(source).inserted
        probeKickedLock.unlock()
        guard !alreadyKicked else { return }

        guard let url = URL(string: source), url.scheme == "psyche" else { return }
        Task.detached(priority: .utility) {
            guard let resolved = resolvePsycheFileURLForNativeText(url: url) else { return }
            await Self.probeAndPublishTrackSize(asset: AVAsset(url: resolved), src: source, via: "bounds-kick")
        }
    }

    /// Record a video's display size from container metadata.
    private static func probeAndPublishTrackSize(asset: AVAsset, src: String, via: String) async {
        guard NativeMediaImageCache.shared.size(forSource: src) == nil,
              let track = try? await asset.loadTracks(withMediaType: .video).first,
              let (natural, transform) = try? await track.load(.naturalSize, .preferredTransform)
        else { return }
        let rect = CGRect(origin: .zero, size: natural).applying(transform)
        let displaySize = CGSize(width: abs(rect.width), height: abs(rect.height))
        guard displaySize.width > 0, displaySize.height > 0 else { return }
        NativeMediaImageCache.shared.recordSize(displaySize, forSource: src)
        imgLogger.info("[PsycheVideo][Probe] via=\(via) track size=\(Int(displaySize.width))x\(Int(displaySize.height)) src=\(src) — publishing before thumbnail generation")
        await MainActor.run {
            NotificationCenter.default.post(name: .psycheAttachmentSizeChanged, object: src)
        }
    }

    /// The 200-vs-real-height fact, with a timestamp.
    private func logBoundsBranch(_ branch: Int, height: CGFloat, aspect: CGFloat, width: CGFloat) {
        guard branch != lastBoundsBranch else { return }
        lastBoundsBranch = branch
        let name = ["placeholder", "recordedSize", "thumbnail"][branch]
        imgLogger.info("[PsycheVideo][Bounds] branch=\(name) h=\(String(format: "%.0f", height)) aspect=\(String(format: "%.2f", aspect)) w=\(String(format: "%.0f", width)) src=\(source)")
    }

    func beginLoadingIfNeeded() {
        guard thumbnail == nil, !isLoading else { return }
        isLoading = true

        let src = source
        imgLogger.info("[PsycheVideo][LoadStart] sizeKnown=\(NativeMediaImageCache.shared.size(forSource: src) != nil) src=\(src)")
        Task.detached(priority: .userInitiated) {
            var fileURL: URL?
            if let url = URL(string: src), url.scheme == "psyche" {
                fileURL = resolvePsycheFileURLForNativeText(url: url)
            } else if let url = URL(string: src) {
                fileURL = url
            }

            guard let fileURL else {
                await MainActor.run { self.isLoading = false }
                return
            }

            let cacheKey = fileURL.path
            if let cached = NativeMediaImageCache.shared.image(for: "thumb:" + cacheKey) {
                await MainActor.run {
                    self.thumbnail = cached
                    self.resolvedURL = fileURL
                    self.isLoading = false
                    self.onLoad?()
                    NotificationCenter.default.post(name: .psycheAttachmentSizeChanged, object: src)
                }
                return
            }

            let asset = AVAsset(url: fileURL)

            await Self.probeAndPublishTrackSize(asset: asset, src: src, via: "thumbnail-load")

            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 400, height: 400)

            var thumb: UIImage?
            do {
                let (cgImage, _) = try await generator.image(at: .zero)
                thumb = UIImage(cgImage: cgImage)
            } catch {
            }

            if let thumb {
                NativeMediaImageCache.shared.set(thumb, for: "thumb:" + cacheKey)
                NativeMediaImageCache.shared.recordSize(thumb.size, forSource: src)
            }

            let thumbSnapshot = thumb
            await MainActor.run {
                self.thumbnail = thumbSnapshot
                self.resolvedURL = fileURL
                self.isLoading = false
                self.onLoad?()
                if thumbSnapshot != nil {
                    NotificationCenter.default.post(name: .psycheAttachmentSizeChanged, object: src)
                }
            }
        }
    }

    func makeView(width: CGFloat) -> UIView {
        let maxW = min(width, 400)
        if let thumb = thumbnail {
            return makeThumbnailView(thumb, maxWidth: maxW, totalWidth: width)
        } else {
            return makePlaceholderView(maxWidth: maxW, totalWidth: width)
        }
    }

    private func makeThumbnailView(_ thumb: UIImage, maxWidth: CGFloat, totalWidth: CGFloat) -> UIView {
        let aspect = thumb.size.height / max(thumb.size.width, 1)
        let h = min(maxWidth * aspect, UIScreen.main.bounds.height / 2)

        let container = UIView(frame: CGRect(x: 0, y: 0, width: totalWidth, height: h + 24))
        container.backgroundColor = .clear

        let thumbView = UIImageView(image: thumb)
        thumbView.contentMode = .scaleAspectFill
        thumbView.frame = CGRect(x: 0, y: 0, width: maxWidth, height: h)
        thumbView.layer.cornerRadius = 8
        thumbView.clipsToBounds = true
        container.addSubview(thumbView)

        let overlay = UIView(frame: thumbView.frame)
        overlay.backgroundColor = UIColor.black.withAlphaComponent(0.3)
        overlay.layer.cornerRadius = 8
        overlay.clipsToBounds = true
        container.addSubview(overlay)

        let playIcon = UIImageView(image: PsycheIcon.uiImage(for: "play.circle.fill", pointSize: 44))
        playIcon.tintColor = .white.withAlphaComponent(0.9)
        playIcon.sizeToFit()
        playIcon.center = CGPoint(x: maxWidth / 2, y: h / 2)
        container.addSubview(playIcon)

        let filename = source.components(separatedBy: "/").last ?? source
        let filmIcon = UIImageView(image: PsycheIcon.uiImage(for: "film", pointSize: 10))
        filmIcon.tintColor = .secondaryLabel
        filmIcon.frame = CGRect(x: 0, y: h + 6, width: 14, height: 12)
        container.addSubview(filmIcon)

        let label = UILabel()
        label.text = filename
        label.font = .systemFont(ofSize: 12)
        label.textColor = .secondaryLabel
        label.lineBreakMode = .byTruncatingMiddle
        label.frame = CGRect(x: 18, y: h + 4, width: maxWidth - 18, height: 16)
        container.addSubview(label)

        container.isUserInteractionEnabled = true
        let tap = VideoTapGesture(target: nil, action: nil)
        tap.fileURL = resolvedURL
        tap.addTarget(tap, action: #selector(VideoTapGesture.handleTap))
        container.addGestureRecognizer(tap)

        return container
    }

    private func makePlaceholderView(maxWidth: CGFloat, totalWidth: CGFloat) -> UIView {
        let h = Self.placeholderHeight
        let container = UIView(frame: CGRect(x: 0, y: 0, width: totalWidth, height: h))

        let bg = UIView(frame: CGRect(x: 0, y: 0, width: maxWidth, height: h))
        bg.backgroundColor = .secondarySystemBackground
        bg.layer.cornerRadius = 8
        bg.clipsToBounds = true
        container.addSubview(bg)

        let icon = UIImageView(image: PsycheIcon.uiImage(for: "play.circle.fill", pointSize: 44))
        icon.tintColor = .tertiaryLabel
        icon.sizeToFit()
        icon.center = CGPoint(x: bg.bounds.midX, y: bg.bounds.midY - 12)
        bg.addSubview(icon)

        let filename = source.components(separatedBy: "/").last ?? source
        let label = UILabel()
        label.text = filename
        label.font = .systemFont(ofSize: 12)
        label.textColor = .secondaryLabel
        label.textAlignment = .center
        label.frame = CGRect(x: 8, y: icon.frame.maxY + 8, width: bg.bounds.width - 16, height: 16)
        bg.addSubview(label)

        return container
    }
}
