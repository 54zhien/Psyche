//
//  ImageAttachment.swift
//  Psyche
//

import AVFoundation
import Combine
import CoreText
import Photos
import SwiftUI
import UIKit

// MARK: - Image Attachment

/// Loading happens in a detached task, but every mutation of this object still hops back to the main
/// actor; the detached work only reads immutable entry data and hops for anything else.
final class ImageAttachment: NSTextAttachment, @unchecked Sendable {
    let source: String
    let theme: SelectableMarkdownTheme
    /// Assistant message this attachment belongs to, for resolving all sibling images in the same message
    /// when the user taps to preview.
    var messageId: UUID?
    /// Fingerprint (size+mtime) of the file that produced `loadedImage`.
    var loadedFingerprint: String?
    /// Set by `invalidateLoadedImage` when the on-disk file changed, so `updateAttachmentViews` rebuilds
    /// the `UIImageView` instead of reusing the previous view.
    var needsViewRebuild: Bool = false
    private(set) var loadedImage: UIImage?
    /// Resolved file URL of the loaded source (kept for preview/inspection).
    private var resolvedFileURL: URL?
    /// Monotonic load generation.
    private var loadGeneration: Int = 0
    private var isLoading = false
    /// Set when a psyche:// file was not found; allows retry on next render.
    private var fileNotFound = false
    /// Number of file-not-found retries remaining (prevents infinite polling).
    private var retriesRemaining = 15
    /// Callback fired after image loads so the text view can refresh layout.
    var onLoad: (() -> Void)?

    /// [AttachHotPath] Per-instance counters: prove or refute that streaming re-runs layout / decode for
    /// the same image attachment.
    fileprivate var attachmentBoundsCallCount: Int = 0
    fileprivate var makeViewCallCount: Int = 0

    init(source: String, theme: SelectableMarkdownTheme, messageId: UUID? = nil) {
        self.source = source
        self.theme = theme
        self.messageId = messageId
        super.init(data: nil, ofType: nil)
        self.image = Self.transparentImage
        AppLogger(category: "AttachHotPath").info("[IMG][CTOR] src=\(Self.shortSrc(source)) ptr=\(ObjectIdentifier(self).hashValue & 0xFFFFFF)")
    }

    static func shortSrc(_ s: String) -> String {
        let max = 60
        return s.count <= max ? s : "…" + String(s.suffix(max - 1))
    }

    /// Rewrite a markdown image source so relative paths resolve against the active session's workspace
    /// directory.
    static func canonicalizeMarkdownImageSource(_ src: String) -> String {
        if let colon = src.firstIndex(of: ":") {
            let maybeScheme = src[src.startIndex..<colon]
            if !maybeScheme.isEmpty && maybeScheme.allSatisfy({ $0.isLetter }) {
                if src.hasPrefix("psyche://"), URL(string: src) == nil,
                   let fixed = encodeRawPsycheURL(src) {
                    return fixed.absoluteString
                }
                return src
            }
        }
        var trimmed = src
        while trimmed.hasPrefix("./") { trimmed.removeFirst(2) }
        while trimmed.hasPrefix("/") { trimmed.removeFirst() }
        let segments = trimmed.split(separator: "/", omittingEmptySubsequences: false)
        let encoded = segments.map { seg -> String in
            String(seg).addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? String(seg)
        }.joined(separator: "/")
        return "psyche://workspace/\(encoded)"
    }

    /// Drop the currently-loaded bitmap so the next `beginLoadingIfNeeded` re-reads the source from disk.
    func invalidateLoadedImage() {
        AppLogger(category: "AttachHotPath")
            .info("[IMG][INVALIDATE] src=\(Self.shortSrc(self.source)) ptr=\(ObjectIdentifier(self).hashValue & 0xFFFFFF) hadImg=\(self.loadedImage != nil) wasLoading=\(self.isLoading) gen=\(self.loadGeneration)")
        loadedImage = nil
        loadedFingerprint = nil
        resolvedFileURL = nil
        fileNotFound = false
        retriesRemaining = 15
        needsViewRebuild = true
        loadGeneration &+= 1
        isLoading = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private static let transparentImage: UIImage = {
        UIGraphicsImageRenderer(size: CGSize(width: 1, height: 1)).image { _ in }
    }()

    private static let placeholderHeight: CGFloat = 200
    /// Match MarkdownUI's maxWidth: 400 for images.
    private static let maxImageWidth: CGFloat = 400
    /// Breathing room reserved on every side of the rendered image inside its attachment box so the drop
    /// shadow (radius 4, y-offset 2) draws fully instead of being clipped by the text view's clipsToBounds
    /// at full-width images.
    private static let imageShadowInset: CGFloat = 6

    override func attachmentBounds(for textContainer: NSTextContainer?, proposedLineFragment lineFrag: CGRect, glyphPosition position: CGPoint, characterIndex charIndex: Int) -> CGRect {
        let rawWidth = lineFrag.width
        let width = (rawWidth / 4.0).rounded() * 4.0
        attachmentBoundsCallCount &+= 1
        let cnt = attachmentBoundsCallCount
        if cnt <= 5 || cnt % 50 == 0 {
            AppLogger(category: "AttachHotPath").info("[IMG][BOUNDS] #\(cnt) src=\(Self.shortSrc(self.source)) ptr=\(ObjectIdentifier(self).hashValue & 0xFFFFFF) rawW=\(String(format: "%.1f", rawWidth)) bucketW=\(String(format: "%.0f", width)) hasImg=\(self.loadedImage != nil)")
        }

        if cnt <= 5 || cnt % 50 == 0 {
            let branch = loadedImage != nil ? "LOADED"
                : (NativeMediaImageCache.shared.size(forSource: Self.canonicalizeMarkdownImageSource(source)) != nil ? "KNOWN-SIZE" : "PLACEHOLDER-200")
            AppLogger(category: "AttachHotPath")
                .info("[IMG][BOUNDS-BRANCH] #\(cnt) src=\(Self.shortSrc(self.source)) ptr=\(ObjectIdentifier(self).hashValue & 0xFFFFFF) branch=\(branch)")
        }

        if let img = loadedImage {
            let boxWidth = min(min(width, img.size.width + Self.imageShadowInset * 2), Self.maxImageWidth)
            let imgWidth = max(boxWidth - Self.imageShadowInset * 2, 40)
            let aspect = img.size.height / max(img.size.width, 1)
            let maxH = UIScreen.main.bounds.height / 2
            let h = min(imgWidth * aspect, maxH)


            return CGRect(x: 0, y: 0, width: imgWidth + Self.imageShadowInset * 2,
                          height: h + Self.imageShadowInset * 2)
        }
        let canonicalSrc = Self.canonicalizeMarkdownImageSource(source)
        if let knownSize = NativeMediaImageCache.shared.size(forSource: canonicalSrc) {
            let boxWidth = min(min(width, knownSize.width + Self.imageShadowInset * 2), Self.maxImageWidth)
            let imgWidth = max(boxWidth - Self.imageShadowInset * 2, 40)
            let aspect = knownSize.height / max(knownSize.width, 1)
            let maxH = UIScreen.main.bounds.height / 2
            let h = min(imgWidth * aspect, maxH)
            return CGRect(x: 0, y: 0, width: imgWidth + Self.imageShadowInset * 2,
                          height: h + Self.imageShadowInset * 2)
        }
        if rawWidth < Self.unconstrainedProbeWidth {
            Self.kickHeaderProbe(source: source, canonicalSrc: canonicalSrc)
        }
        let placeholderWidth = min(width, Self.maxImageWidth)
        return CGRect(x: 0, y: 0, width: placeholderWidth, height: Self.placeholderHeight)
    }

    /// Width at or above which a `lineFrag.width` is TextKit's "unconstrained" probe rather than a real
    /// container width.
    static let unconstrainedProbeWidth: CGFloat = 1_000_000

    /// Sources a probe has already been attempted for, so a method called once per layout pass cannot queue
    /// the same work repeatedly.
    private static let probeKickedLock = NSLock()
    private static var probeKicked: Set<String> = []

    /// Run `probeAndPublishSize` OFF the layout pass, once per source.
    private static func kickHeaderProbe(source: String, canonicalSrc: String) {
        guard NativeMediaImageCache.shared.size(forSource: canonicalSrc) == nil else { return }
        probeKickedLock.lock()
        let alreadyKicked = !probeKicked.insert(canonicalSrc).inserted
        probeKickedLock.unlock()
        guard !alreadyKicked else { return }

        guard let url = URL(string: canonicalSrc), url.scheme == "psyche" else { return }
        Task.detached(priority: .utility) {
            guard let resolved = resolvePsycheFileURLForNativeText(url: url) else { return }
            imgLogger.info("[PsycheImage][Probe] bounds-kick src=\(canonicalSrc) — placeholder branch had no recorded size")
            Self.probeAndPublishSize(at: resolved, canonicalSrc: canonicalSrc)
        }
    }

    /// Read pixel dimensions from the file HEADER only - CGImageSource property lookup decodes no pixel
    /// data, so this is millisecond-cheap even on multi-MB files.
    private static func probePixelSize(at url: URL) -> CGSize? {
        let opts = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let src = CGImageSourceCreateWithURL(url as CFURL, opts),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, opts) as? [CFString: Any],
              let w = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue,
              let h = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue,
              w > 0, h > 0 else { return nil }
        if let o = (props[kCGImagePropertyOrientation] as? NSNumber)?.uint32Value, (5...8).contains(o) {
            return CGSize(width: h, height: w)
        }
        return CGSize(width: w, height: h)
    }

    /// Record a header-probed size and kick the cell re-measure chain BEFORE the heavyweight decode runs.
    private static func probeAndPublishSize(at url: URL, canonicalSrc: String) {
        guard NativeMediaImageCache.shared.size(forSource: canonicalSrc) == nil else { return }
        guard let size = probePixelSize(at: url) else { return }
        NativeMediaImageCache.shared.recordSize(size, forSource: canonicalSrc)
        imgLogger.info("[PsycheImage][Probe] header size=\(Int(size.width))x\(Int(size.height)) src=\(canonicalSrc) — publishing before full decode")
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: .psycheAttachmentSizeChanged, object: canonicalSrc)
        }
    }

    /// The only code path that writes `loadedImage`.
    private func adoptLoaded(_ image: UIImage, fingerprint: String, canonicalSrc: String, via: String) {
        loadedImage = image
        loadedFingerprint = fingerprint
        isLoading = false
        fileNotFound = false
        imgLogger.info("[PsycheImage][Adopt] via=\(via) src=\(canonicalSrc) size=\(Int(image.size.width))x\(Int(image.size.height))")
        onLoad?()
        NotificationCenter.default.post(name: .psycheAttachmentSizeChanged, object: canonicalSrc)
    }

    func beginLoadingIfNeeded() {
        let canonicalSrc = Self.canonicalizeMarkdownImageSource(source)
        if canonicalSrc != source {
            imgLogger.info("[PsycheImage][Load] canonicalized src=\(self.source) → \(canonicalSrc)")
        }

        let fpKey = psycheMediaCacheKey(for: canonicalSrc)
        if loadedImage == nil, let cached = NativeMediaImageCache.shared.image(for: fpKey) {
            adoptLoaded(cached, fingerprint: fpKey, canonicalSrc: canonicalSrc, via: "memory-cache")
            return
        }

        guard loadedImage == nil, !isLoading else {
            imgLogger.info("[PsycheImage][Load] skip src=\(self.source) alreadyLoaded=\(self.loadedImage != nil) isLoading=\(self.isLoading) — the in-flight completion or the next render's cache check will adopt")
            return
        }
        fileNotFound = false
        guard retriesRemaining > 0 else {
            imgLogger.warning("[PsycheImage][Load] no retries left src=\(self.source)")
            return
        }
        retriesRemaining -= 1
        isLoading = true
        loadGeneration &+= 1
        let gen = loadGeneration
        let parsedURL = URL(string: canonicalSrc)
        imgLogger.info("[PsycheImage][Load] START gen=\(gen) src=\(canonicalSrc) scheme=\(parsedURL?.scheme ?? "nil") host=\(parsedURL?.host ?? "nil") path=\(parsedURL?.path ?? "nil") ext=\(parsedURL?.pathExtension ?? "nil") retriesRemaining=\(self.retriesRemaining)")

        let src = canonicalSrc
        let isPsycheURL = URL(string: src).map { $0.scheme == "psyche" } ?? false
        if !isPsycheURL, NativeMediaImageCache.shared.isRecentlyFailed(src) {
            imgLogger.info("[PsycheImage][Load] SUPPRESSED (recent failure within TTL) src=\(src)")
            isLoading = false
            fileNotFound = true
            return
        }
        imgLogger.info("[PsycheImage][Load] dispatching async load src=\(src) isPsycheURL=\(isPsycheURL)")
        let screenScale = UIScreen.main.scale
        Task.detached(priority: .userInitiated) {
            var fileURL: URL?
            let img: UIImage?
            if let url = URL(string: src), url.scheme == "psyche" {
                imgLogger.info("[PsycheImage][Load] resolving psyche:// URL src=\(src) host=\(url.host ?? "nil") path=\(url.path)")
                if let resolved = resolvePsycheFileURLForNativeText(url: url) {
                    imgLogger.info("[PsycheImage][Load] psyche:// resolved to localPath=\(resolved.path)")
                    fileURL = resolved
                    Self.probeAndPublishSize(at: resolved, canonicalSrc: src)
                    if let data = try? Data(contentsOf: resolved) {
                        imgLogger.info("[PsycheImage][Load] read \(data.count) bytes from localPath=\(resolved.path)")
                        let downsampled = downsampleImageData(data, maxPixelSize: displayTargetPixels(for: data, screenScale: screenScale))
                        if let downsampled {
                            imgLogger.info("[PsycheImage][Load] downsample OK src=\(src) resultSize=\(downsampled.size.width)x\(downsampled.size.height)")
                        } else {
                            imgLogger.error("[PsycheImage][Load] downsample FAILED src=\(src) dataSize=\(data.count)")
                        }
                        img = downsampled
                    } else {
                        imgLogger.error("[PsycheImage][Load] Data(contentsOf:) FAILED localPath=\(resolved.path)")
                        img = nil
                    }
                } else {
                    imgLogger.warning("[PsycheImage][Load] resolvePsycheFileURLForNativeText returned nil src=\(src)")
                    img = nil
                }
            } else if let url = URL(string: src), url.scheme == "http" || url.scheme == "https" {
                imgLogger.info("[PsycheImage][Load] fetching HTTP(S) url=\(src)")
                if let data = try? Data(contentsOf: url) {
                    imgLogger.info("[PsycheImage][Load] HTTP fetched \(data.count) bytes src=\(src)")
                    img = downsampleImageData(data, maxPixelSize: displayTargetPixels(for: data, screenScale: screenScale))
                } else {
                    imgLogger.warning("[PsycheImage][Load] HTTP fetch FAILED src=\(src)")
                    img = nil
                }
            } else if let url = URL(string: src) {
                imgLogger.info("[PsycheImage][Load] trying file/relative URL scheme=\(url.scheme ?? "nil") path=\(url.path)")
                fileURL = url
                Self.probeAndPublishSize(at: url, canonicalSrc: src)
                if let data = try? Data(contentsOf: url) {
                    imgLogger.info("[PsycheImage][Load] file loaded \(data.count) bytes src=\(src)")
                    img = downsampleImageData(data, maxPixelSize: displayTargetPixels(for: data, screenScale: screenScale))
                } else {
                    imgLogger.warning("[PsycheImage][Load] file load FAILED src=\(src)")
                    img = nil
                }
            } else {
                imgLogger.error("[PsycheImage][Load] cannot parse URL src=\(src)")
                img = nil
            }

            let postLoadKey = psycheMediaCacheKey(for: src)
            if let img {
                imgLogger.info("[PsycheImage][Load] SUCCESS src=\(src) finalSize=\(img.size.width)x\(img.size.height) — caching in memory")
                NativeMediaImageCache.shared.set(img, for: postLoadKey)
                NativeMediaImageCache.shared.recordSize(img.size, forSource: src)
                if !isPsycheURL { NativeMediaImageCache.shared.clearFailure(src) }
            } else {
                imgLogger.warning("[PsycheImage][Load] FAILED src=\(src) — no image produced")
                if !isPsycheURL { NativeMediaImageCache.shared.recordFailure(src) }
            }

            let resolvedURLSnapshot = fileURL
            await MainActor.run {
                guard gen == self.loadGeneration else {
                    imgLogger.info("[PsycheImage][Load] DROP STALE completion gen=\(gen) current=\(self.loadGeneration) src=\(src)")
                    return
                }
                self.resolvedFileURL = resolvedURLSnapshot
                if let img {
                    self.adoptLoaded(img, fingerprint: postLoadKey, canonicalSrc: src, via: "disk-load")
                } else {
                    self.isLoading = false
                    if isPsycheURL && self.retriesRemaining > 0 {
                        imgLogger.info("[PsycheImage][Load] RETRY scheduled src=\(src) retriesRemaining=\(self.retriesRemaining)")
                        self.fileNotFound = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
                            guard let self, self.fileNotFound else { return }
                            self.beginLoadingIfNeeded()
                        }
                    } else {
                        if isPsycheURL {
                            imgLogger.error("[PsycheImage][Load] GAVE UP src=\(src) — all retries exhausted")
                        }
                        self.onLoad?()
                    }
                }
            }
        }
    }


    func makeView(width: CGFloat) -> UIView {
        makeViewCallCount &+= 1
        AppLogger(category: "AttachHotPath").info("[IMG][MAKEVIEW] #\(self.makeViewCallCount) src=\(Self.shortSrc(self.source)) ptr=\(ObjectIdentifier(self).hashValue & 0xFFFFFF) hasImg=\(self.loadedImage != nil) width=\(String(format: "%.0f", width))")
        if let img = loadedImage {
            imgLogger.info("[PsycheImage][MakeView] rendering LOADED image src=\(self.source) imgSize=\(img.size.width)x\(img.size.height) containerWidth=\(width)")
            return makeImageView(img, width: width)
        } else {
            imgLogger.info("[PsycheImage][MakeView] rendering PLACEHOLDER src=\(self.source) containerWidth=\(width) fileNotFound=\(self.fileNotFound) retriesRemaining=\(self.retriesRemaining)")
            return makePlaceholderView(width: width)
        }
    }

    private func makeImageView(_ img: UIImage, width: CGFloat) -> UIView {
        let boxWidth = min(min(width, img.size.width + Self.imageShadowInset * 2), Self.maxImageWidth)
        let imgWidth = max(boxWidth - Self.imageShadowInset * 2, 40)
        let aspect = img.size.height / max(img.size.width, 1)
        let maxH = UIScreen.main.bounds.height / 2
        let h = min(imgWidth * aspect, maxH)
        imgLogger.info("[PsycheImage][MakeView] layout src=\(self.source) displayWidth=\(imgWidth) displayHeight=\(h) aspect=\(aspect) maxImageWidth=\(Self.maxImageWidth)")

        let shadowInset: CGFloat = Self.imageShadowInset
        let container = UIView(frame: CGRect(x: 0, y: 0, width: imgWidth + shadowInset * 2, height: h + shadowInset * 2))
        container.backgroundColor = .clear
        container.clipsToBounds = false

        let shadowView = UIView(frame: CGRect(x: shadowInset, y: shadowInset, width: imgWidth, height: h))
        shadowView.backgroundColor = .clear
        shadowView.layer.shadowColor = UIColor.black.cgColor
        shadowView.layer.shadowOpacity = 0.15
        shadowView.layer.shadowRadius = 4
        shadowView.layer.shadowOffset = CGSize(width: 0, height: 2)
        shadowView.layer.shadowPath = UIBezierPath(roundedRect: CGRect(x: 0, y: 0, width: imgWidth, height: h), cornerRadius: 8).cgPath

        let imageView = UIImageView(image: img)
        imageView.contentMode = .scaleAspectFit
        imageView.backgroundColor = .black
        imageView.frame = shadowView.bounds
        imageView.layer.cornerRadius = 8
        imageView.clipsToBounds = true
        imageView.isUserInteractionEnabled = true

        let tap = ImageTapGesture(target: nil, action: nil)
        tap.attachedImage = img
        tap.sourceURL = source
        tap.messageId = messageId
        tap.addTarget(tap, action: #selector(ImageTapGesture.handleTap))
        imageView.addGestureRecognizer(tap)

        shadowView.addSubview(imageView)
        container.addSubview(shadowView)
        return container
    }

    private func makePlaceholderView(width: CGFloat) -> UIView {
        let h = Self.placeholderHeight
        let container = UIView(frame: CGRect(x: 0, y: 0, width: width, height: h))

        let bg = UIView(frame: CGRect(x: 0, y: 0, width: min(width, 400), height: h))
        bg.backgroundColor = .secondarySystemBackground
        bg.layer.cornerRadius = 8
        bg.clipsToBounds = true
        container.addSubview(bg)

        let icon = UIImageView(image: PsycheIcon.uiImage(for: "photo", pointSize: 32))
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
