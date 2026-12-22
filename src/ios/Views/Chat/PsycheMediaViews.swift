import SwiftUI
import AVKit
import Photos
import QuickLook


private let psycheLogger = AppLogger(category: "PsycheMedia")
// MARK: - psyche:// Media Provider

// MARK: Media Cache — avoids re-loading/decoding when LazyVStack recycles cells

final class PsycheMediaCache {
    static let shared = PsycheMediaCache()

    /// Downsampled UIImage cache keyed by absolute psyche:// URL string.
    private let imageCache = NSCache<NSString, UIImage>()
    /// Video thumbnail cache keyed by file path.
    private let thumbnailCache = NSCache<NSString, UIImage>()
    /// Resolved host file URL cache keyed by psyche:// URL string.
    private let resolvedURLCache = NSCache<NSString, NSURL>()

    private init() {
        imageCache.countLimit = 50
        thumbnailCache.countLimit = 30
    }

    func image(for key: String) -> UIImage? {
        imageCache.object(forKey: key as NSString)
    }

    func setImage(_ image: UIImage, for key: String) {
        imageCache.setObject(image, forKey: key as NSString)
    }

    func thumbnail(for key: String) -> UIImage? {
        thumbnailCache.object(forKey: key as NSString)
    }

    func setThumbnail(_ image: UIImage, for key: String) {
        thumbnailCache.setObject(image, forKey: key as NSString)
    }

    func resolvedURL(for key: String) -> URL? {
        resolvedURLCache.object(forKey: key as NSString) as URL?
    }

    func setResolvedURL(_ url: URL, for key: String) {
        resolvedURLCache.setObject(url as NSURL, forKey: key as NSString)
    }

    // MARK: - Fingerprint cache

    /// Cached `size|mtime` fingerprints keyed by resolved host path, with the time each was taken.
    private let fingerprintLock = NSLock()
    private var fingerprints: [String: (value: String, takenAt: CFAbsoluteTime)] = [:]
    private let fingerprintTTL: CFAbsoluteTime = 2.0

    /// Returns a cached fingerprint for `path` if one was taken within the TTL.
    func fingerprint(for path: String) -> String? {
        fingerprintLock.lock()
        defer { fingerprintLock.unlock() }
        guard let hit = fingerprints[path] else { return nil }
        guard CFAbsoluteTimeGetCurrent() - hit.takenAt < fingerprintTTL else {
            fingerprints.removeValue(forKey: path)
            return nil
        }
        return hit.value
    }

    func setFingerprint(_ value: String, for path: String) {
        fingerprintLock.lock()
        defer { fingerprintLock.unlock() }
        fingerprints[path] = (value, CFAbsoluteTimeGetCurrent())
    }

    /// Drop a cached fingerprint so the next read re-stats immediately.
    func invalidateFingerprint(for path: String) {
        fingerprintLock.lock()
        defer { fingerprintLock.unlock() }
        fingerprints.removeValue(forKey: path)
    }
}

/// Downsample an image from data using ImageIO to avoid decoding the full bitmap.
func downsampleImage(data: Data, maxPixelSize: CGFloat = 2048) -> UIImage? {
    let options: [CFString: Any] = [
        kCGImageSourceShouldCache: false
    ]
    guard let source = CGImageSourceCreateWithData(data as CFData, options as CFDictionary) else { return nil }
    let downsampleOptions: [CFString: Any] = [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceShouldCacheImmediately: true,
        kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
    ]
    guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, downsampleOptions as CFDictionary) else {
        return UIImage(data: data)
    }
    return UIImage(cgImage: cgImage)
}

/// Resolve a psyche:// URL with caching to avoid repeated FileManager lookups.
func resolvePsycheFileURLCached(url: URL) -> URL? {
    let sessionScope = AIChatViewModel.activeSessionId ?? "nil"
    let key = "\(sessionScope)|\(url.absoluteString)"
    if let cached = PsycheMediaCache.shared.resolvedURL(for: key) {
        psycheLogger.info("[PsycheImage][ResolveCache] HIT url=\(url.absoluteString) → \(cached.path)")
        return cached
    }
    if let resolved = resolvePsycheFileURL(url: url) {
        let isUnverifiedMountGuess = Thread.isMainThread && url.host == "mounts"
        if !isUnverifiedMountGuess {
            PsycheMediaCache.shared.setResolvedURL(resolved, for: key)
        }
        psycheLogger.info("[PsycheImage][ResolveCache] MISS→resolved url=\(url.absoluteString) → \(resolved.path)")
        return resolved
    }
    psycheLogger.warning("[PsycheImage][ResolveCache] MISS→nil url=\(url.absoluteString)")
    return nil
}

/// Fingerprint-based cache key for a media source string.
func psycheMediaCacheKey(for source: String) -> String {
    guard let url = URL(string: source) else { return source }
    return psycheMediaCacheKey(for: url)
}

func psycheMediaCacheKey(for url: URL) -> String {
    let base = url.absoluteString
    guard url.scheme == "psyche" else { return base }
    guard let fileURL = resolvePsycheFileURLCached(url: url) else {
        return base
    }
    let path = fileURL.path
    if let cached = PsycheMediaCache.shared.fingerprint(for: path) {
        return cached
    }
    var st = stat()
    guard stat(path, &st) == 0 else { return base }
    let secs = st.st_mtimespec.tv_sec
    let nsecs = st.st_mtimespec.tv_nsec
    let size = st.st_size
    let key = "\(base)|\(size)|\(secs).\(nsecs)"
    PsycheMediaCache.shared.setFingerprint(key, for: path)
    return key
}

/// Standard placeholder height for media items to prevent layout jumps when LazyVStack recycles cells
/// and images load asynchronously.
let mediaPlaceholderHeight: CGFloat = 200

let psycheAudioExtensions: Set<String> = ["mp3", "m4a", "wav", "aac", "ogg", "flac"]
let psycheVideoExtensions: Set<String> = ["mp4", "mov", "m4v", "avi", "mkv", "webm"]
let psycheImageExtensions: Set<String> = ["png", "jpg", "jpeg", "gif", "webp", "bmp", "tiff"]
let psycheTextExtensions: Set<String> = [
    "txt", "log", "json", "yaml", "yml", "toml", "xml", "plist",
    "csv", "tsv", "py", "swift", "js", "ts", "jsx", "tsx", "c", "cpp",
    "h", "rs", "go", "java", "rb", "sh", "bash", "zsh", "css", "sql",
    "conf", "ini", "cfg", "env", "gitignore", "dockerfile"
]
let psycheMarkdownExtensions: Set<String> = ["md", "markdown"]
let psycheHTMLExtensions: Set<String> = ["html", "htm", "svg"]
let psycheDocumentExtensions: Set<String> = [
    "pdf",
    "doc", "docx", "xls", "xlsx", "ppt", "pptx",
    "pages", "numbers", "key",
    "rtf", "rtfd",
]

/// Where the in-app file browser should be rooted for a resolved psyche:// folder, and how to label
/// that root.
@MainActor
func psycheFolderBrowseRoot(url: URL, resolved: URL, sessionId: String?) -> (root: URL, label: String) {
    let host = url.host ?? ""
    let components = url.path.split(separator: "/").map(String.init)
    var label = "/var/psyche/\(host)"
    let base: URL?
    switch host {
    case "skills": base = AIChatViewModel.psycheSkillsPersistentDir
    case "memory": base = AIChatViewModel.psycheMemoryPersistentDir
    case "shared": base = AIChatViewModel.psycheSharedPersistentDir
    case "mounts":
        if let name = components.first {
            label += "/\(name)"
            base = MountedFoldersManager.shared.resolvedURL(forName: name)
        } else {
            base = nil
        }
    default:
        base = (sessionId ?? AIChatViewModel.activeSessionId).map {
            AIChatViewModel.psychePersistentBase
                .appendingPathComponent($0, isDirectory: true)
                .appendingPathComponent(host, isDirectory: true)
        }
    }
    let folderPath = resolved.standardized.path
    if let base, folderPath == base.standardized.path || folderPath.hasPrefix(base.standardized.path + "/") {
        return (base, label)
    }
    return (resolved, resolved.lastPathComponent)
}

/// Resolve a psyche:// URL to a host filesystem URL.
func resolvePsycheFileURL(url: URL, sessionId: String? = nil) -> URL? {
    guard let host = url.host else {
        psycheLogger.warning("[ResolvePsycheURL] no host in URL: \(url.absoluteString)")
        return nil
    }
    let subPaths = PsycheURLPathDecoding.subPathCandidates(for: url)

    let fm = FileManager.default

    if let sid = sessionId ?? AIChatViewModel.activeSessionId {
        for subPath in subPaths {
            let persistURL = AIChatViewModel.psychePersistentBase
                .appendingPathComponent(sid, isDirectory: true)
                .appendingPathComponent(host, isDirectory: true)
                .appendingPathComponent(subPath)
            let exists = fm.fileExists(atPath: persistURL.path)
            let fileSize: Int64 = exists ? ((try? fm.attributesOfItem(atPath: persistURL.path)[.size] as? Int64) ?? -1) : 0
            psycheLogger.info("[PsycheImage][Resolve] \(url.absoluteString) → session=\(sid) → \(persistURL.path) exists=\(exists) size=\(fileSize)")
            if exists { return persistURL }
        }
    }

    let globalDirs: [(subdir: String, url: URL)] = [
        ("skills", AIChatViewModel.psycheSkillsPersistentDir),
        ("memory", AIChatViewModel.psycheMemoryPersistentDir),
        ("shared", AIChatViewModel.psycheSharedPersistentDir),
    ]
    for (subdir, globalDir) in globalDirs where host == subdir {
        for subPath in subPaths {
            let candidate = globalDir.appendingPathComponent(subPath)
            if fm.fileExists(atPath: candidate.path) {
                psycheLogger.info("[PsycheImage][Resolve] \(url.absoluteString) → global \(subdir) → \(candidate.path)")
                return candidate
            }
        }
    }

    if host == "mounts" {
        for subPath in subPaths {
            let pieces = subPath.split(separator: "/", maxSplits: 1)
            guard let mountName = pieces.first.map(String.init) else { continue }
            let mountURL: URL? = {
                if Thread.isMainThread {
                    return MainActor.assumeIsolated {
                        MountedFoldersManager.shared.resolvedURL(forName: mountName)
                    }
                } else {
                    var result: URL?
                    DispatchQueue.main.sync {
                        result = MountedFoldersManager.shared.resolvedURL(forName: mountName)
                    }
                    return result
                }
            }()
            if let mountURL {
                let relative = pieces.count > 1 ? String(pieces[1]) : ""
                let candidate: URL = relative.isEmpty
                    ? mountURL
                    : URL(fileURLWithPath: mountURL.path + "/" + relative)
                if Thread.isMainThread {
                    psycheLogger.info("[PsycheImage][Resolve] \(url.absoluteString) → mount '\(mountName)' → \(candidate.path) (unverified, main thread)")
                    return candidate
                }
                if fm.fileExists(atPath: candidate.path) {
                    psycheLogger.info("[PsycheImage][Resolve] \(url.absoluteString) → mount '\(mountName)' → \(candidate.path)")
                    return candidate
                }
            }
        }
    }

    psycheLogger.warning("[PsycheImage][Resolve] \(url.absoluteString) → not found in active session, global dirs, or mounts (cross-session scan disabled for isolation)")
    return nil
}

// MARK: - psyche:// Link Handling

/// SF Symbol icon for a given file extension.
private func psycheFileIcon(for ext: String) -> String {
    switch ext.lowercased() {
    case "py": return "chevron.left.forwardslash.chevron.right"
    case "js", "ts", "jsx", "tsx": return "chevron.left.forwardslash.chevron.right"
    case "swift", "c", "cpp", "h", "rs", "go", "java", "rb": return "chevron.left.forwardslash.chevron.right"
    case "json", "yaml", "yml", "toml", "xml", "plist": return "doc.text"
    case "csv", "tsv": return "tablecells"
    case "txt", "md", "log": return "doc.plaintext"
    case "pdf": return "doc.richtext"
    case "doc", "docx": return "doc.richtext"
    case "xls", "xlsx": return "tablecells"
    case "ppt", "pptx": return "doc.text.image"
    case "pages": return "doc.richtext"
    case "numbers": return "tablecells"
    case "key": return "doc.text.image"
    case "rtf", "rtfd": return "doc.richtext"
    case "zip", "tar", "gz", "bz2": return "doc.zipper"
    case "sh", "bash", "zsh": return "terminal"
    case "html", "css": return "globe"
    case "png", "jpg", "jpeg", "gif", "webp", "bmp", "tiff", "svg": return "photo"
    case "mp3", "m4a", "wav", "aac", "ogg", "flac": return "music.note"
    case "mp4", "mov", "m4v", "avi", "mkv", "webm": return "film"
    default: return "doc"
    }
}

/// Tappable file chip for psyche:// links in Markdown.
private struct PsycheFileChipView: View {
    let url: URL
    @State private var showShareSheet = false

    var body: some View {
        let filename = url.lastPathComponent
        let ext = url.pathExtension.lowercased()

        Button {
            showShareSheet = true
        } label: {
            HStack(spacing: 6) {
                PsycheFileTypeIconView(fileExtension: ext, size: 17)
                    .accessibilityHidden(true)
                Text(filename)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundColor(ChatColors.primaryText)
                    .lineLimit(1)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(ChatColors.toolBg)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(ChatColors.toolBorder, lineWidth: 1))
        }
        .sheet(isPresented: $showShareSheet) {
            if let fileURL = resolvePsycheFileURL(url: url) {
                PsycheShareSheet(url: fileURL)
            }
        }
    }
}


/// Displays user-attached files above the message bubble.
struct AsyncImageTile: View {
    let meta: AttachmentMeta
    let tileSize: CGFloat
    let onTap: () -> Void
    @State private var thumbnail: UIImage?

    var body: some View {
        Button {
            onTap()
        } label: {
            if let img = thumbnail {
                Image(uiImage: img)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: tileSize, height: tileSize)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .strokeBorder(Color.primary.opacity(0.15), lineWidth: 0.5)
                    )
                    .shadow(color: .black.opacity(0.08), radius: 2, x: 0, y: 1)
            } else {
                attachmentPlaceholderTile(icon: "photo", size: tileSize)
            }
        }
        .buttonStyle(.plain)
        .task(id: psycheMediaCacheKey(for: meta.psycheURL)) { loadThumbnail() }
    }

    private func loadThumbnail() {
        let cacheKey = "attach:\(psycheMediaCacheKey(for: meta.psycheURL))"
        if let cached = NativeMediaImageCache.shared.image(for: cacheKey) {
            thumbnail = cached
            return
        }
        guard let url = URL(string: meta.psycheURL),
              let fileURL = resolvePsycheFileURLCached(url: url) else { return }
        Task.detached(priority: .utility) {
            guard let data = try? Data(contentsOf: fileURL),
                  let img = downsampleImageData(data, maxPixelSize: 256) else { return }
            NativeMediaImageCache.shared.set(img, for: cacheKey)
            await MainActor.run { thumbnail = img }
        }
    }
}

/// Async video tile - generates thumbnail off the main thread, caches via NativeMediaImageCache.
struct AsyncVideoTile: View {
    let meta: AttachmentMeta
    let tileSize: CGFloat
    @Environment(\.openURL) private var openURL
    @State private var thumbnail: UIImage?

    var body: some View {
        Button {
            if let url = URL(string: meta.psycheURL) { openURL(url) }
        } label: {
            ZStack(alignment: .bottomLeading) {
                if let img = thumbnail {
                    Image(uiImage: img)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: tileSize, height: tileSize)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8)
                                .strokeBorder(Color.primary.opacity(0.15), lineWidth: 0.5)
                        )
                        .shadow(color: .black.opacity(0.08), radius: 2, x: 0, y: 1)
                } else {
                    attachmentPlaceholderTile(icon: "film", size: tileSize)
                }

                PsycheIconView(.play, size: 11)
                    .foregroundStyle(.white)
                    .padding(4)
                    .background(.black.opacity(0.5))
                    .clipShape(Circle())
                    .padding(4)
            }
        }
        .buttonStyle(.plain)
        .task(id: psycheMediaCacheKey(for: meta.psycheURL)) { loadThumbnail() }
    }

    private func loadThumbnail() {
        let cacheKey = "attach:\(psycheMediaCacheKey(for: meta.psycheURL))"
        if let cached = NativeMediaImageCache.shared.image(for: cacheKey) {
            thumbnail = cached
            return
        }
        guard let url = URL(string: meta.psycheURL),
              let fileURL = resolvePsycheFileURLCached(url: url) else { return }
        Task.detached(priority: .utility) {
            let asset = AVAsset(url: fileURL)
            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 256, height: 256)
            guard let cgImage = try? generator.copyCGImage(at: .zero, actualTime: nil) else { return }
            let img = UIImage(cgImage: cgImage)
            NativeMediaImageCache.shared.set(img, for: cacheKey)
            await MainActor.run { thumbnail = img }
        }
    }
}

/// Shared placeholder tile for image/video attachments.
private func attachmentPlaceholderTile(icon: String, size: CGFloat) -> some View {
    VStack(spacing: 4) {
        PsycheIconView(systemName: icon, size: 22)
            .foregroundStyle(.tertiary)
    }
    .frame(width: size, height: size)
    .background(Color(.systemGray6))
    .clipShape(RoundedRectangle(cornerRadius: 8))
}

/// Shows attachment previews for queued messages using InputAttachment cache URLs.
struct AsyncCacheURLImageTile: View {
    let cacheURL: URL
    let tileSize: CGFloat
    @State private var thumbnail: UIImage?

    var body: some View {
        Group {
            if let img = thumbnail {
                Image(uiImage: img)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: tileSize, height: tileSize)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
            } else {
                attachmentPlaceholderTile(icon: "photo", size: tileSize)
            }
        }
        .task(id: cacheURL) { loadThumbnail() }
    }

    private func loadThumbnail() {
        let cacheKey = "attach:\(cacheURL.path)"
        if let cached = NativeMediaImageCache.shared.image(for: cacheKey) {
            thumbnail = cached
            return
        }
        Task.detached(priority: .utility) {
            guard let data = try? Data(contentsOf: cacheURL),
                  let img = downsampleImageData(data, maxPixelSize: 256) else { return }
            NativeMediaImageCache.shared.set(img, for: cacheKey)
            await MainActor.run { thumbnail = img }
        }
    }
}

/// Environment action for handling psyche:// and http(s):// URL taps.
struct PsycheURLAction {
    var handler: (URL) -> OpenURLAction.Result
    func callAsFunction(_ url: URL) -> OpenURLAction.Result { handler(url) }
}

private struct PsycheURLKey: EnvironmentKey {
    static let defaultValue = PsycheURLAction { _ in .systemAction }
}

extension EnvironmentValues {
    var openPsycheURL: PsycheURLAction {
        get { self[PsycheURLKey.self] }
        set { self[PsycheURLKey.self] = newValue }
    }
}

/// Thin modifier that overrides `\.openURL` for a subtree and forwards to the top-level
/// `\.openPsycheURL` action.
struct PsycheOpenURLHandler: ViewModifier {
    @Environment(\.openPsycheURL) private var openPsycheURL

    func body(content: Content) -> some View {
        content
            .environment(\.openURL, OpenURLAction { url in
                openPsycheURL(url)
            })
    }
}


extension URL: @retroactive Identifiable {
    public var id: String { absoluteString }
}

private struct PsycheImageView: View {
    let url: URL?
    @State private var showFullscreen = false
    @State private var loadedImage: UIImage?
    @State private var loadAttempt = 0
    @State private var didNotifySizeChange = false

    var body: some View {
        if let url, url.scheme == "psyche" {
            let ext = url.pathExtension.lowercased()
            let _ = psycheLogger.info("[PsycheImage][View] render url=\(url.absoluteString) ext=\(ext) hasLoadedImage=\(self.loadedImage != nil) attempt=\(self.loadAttempt)")
            if psycheAudioExtensions.contains(ext) {
                if let fileURL = resolvePsycheFileURLCached(url: url) {
                    PsycheAudioPlayerView(url: url, fileURL: fileURL)
                }
            } else if psycheVideoExtensions.contains(ext) {
                if let fileURL = resolvePsycheFileURLCached(url: url) {
                    PsycheVideoPlayerView(url: url, fileURL: fileURL)
                }
            } else {
                psycheImageContent(url: url)
                    .task(id: psycheMediaCacheKey(for: url)) {
                        await loadWithRetry(url: url)
                    }
            }
        } else if let url {
            let maxH = UIScreen.main.bounds.height / 2
            AsyncImage(url: url) { phase in
                switch phase {
                case .success(let image):
                    image
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(maxWidth: 400, maxHeight: maxH, alignment: .leading)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                        .overlay(RoundedRectangle(cornerRadius: 8)
                            .stroke(Color(UIColor.separator).opacity(0.5), lineWidth: 0.5))
                        .shadow(color: .black.opacity(0.15), radius: 4, x: 0, y: 2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .onTapGesture { showFullscreen = true }
                        .fullScreenCover(isPresented: $showFullscreen) {
                            AsyncImagePreviewView(url: url)
                        }
                        .modifier(DismissImmersiveCoversListener {
                            if showFullscreen { showFullscreen = false }
                        })
                case .failure:
                    Label("Image failed to load", image: "psyche_file_photo")
                        .foregroundColor(ChatColors.secondaryText)
                default:
                    ProgressView()
                }
            }
        }
    }

    @ViewBuilder
    private func psycheImageContent(url: URL) -> some View {
        let maxH = UIScreen.main.bounds.height / 2
        if let image = loadedImage {
            Image(uiImage: image)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(maxWidth: 400, maxHeight: maxH, alignment: .leading)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8)
                    .stroke(Color(UIColor.separator).opacity(0.5), lineWidth: 0.5))
                .shadow(color: .black.opacity(0.15), radius: 4, x: 0, y: 2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .onTapGesture { showFullscreen = true }
                .fullScreenCover(isPresented: $showFullscreen) {
                    ImagePreviewView(image: image, source: .markdown(url.absoluteString))
                }
                .modifier(DismissImmersiveCoversListener {
                    if showFullscreen { showFullscreen = false }
                })
        } else {
            VStack(spacing: 8) {
                if loadAttempt > 0 {
                    ProgressView()
                } else {
                    PsycheIconView(.photo, size: 28)
                }
                Text(url.lastPathComponent)
                    .lineLimit(1)
                    .font(.caption)
            }
            .foregroundColor(ChatColors.secondaryText)
            .frame(maxWidth: 400, minHeight: mediaPlaceholderHeight, maxHeight: mediaPlaceholderHeight)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(ChatColors.secondaryBg)
            .clipShape(RoundedRectangle(cornerRadius: 8))
        }
    }

    private func loadWithRetry(url: URL) async {
        let cacheKey = psycheMediaCacheKey(for: url)
        psycheLogger.info("[PsycheImage][MarkdownUI] loadWithRetry START url=\(url.absoluteString)")
        if let cached = PsycheMediaCache.shared.image(for: cacheKey) {
            psycheLogger.info("[PsycheImage][MarkdownUI] CACHE HIT url=\(url.absoluteString) size=\(cached.size.width)x\(cached.size.height)")
            loadedImage = cached
            notifySizeChangeOnce()
            return
        }
        for attempt in 0..<6 {
            if attempt > 0 {
                try? await Task.sleep(nanoseconds: 500_000_000)
            }
            loadAttempt = attempt
            if let fileURL = resolvePsycheFileURLCached(url: url) {
                psycheLogger.info("[PsycheImage][MarkdownUI] attempt=\(attempt) url=\(url.absoluteString) resolved=\(fileURL.path) exists=\(FileManager.default.fileExists(atPath: fileURL.path))")
                let image = await Task.detached(priority: .userInitiated) {
                    guard let data = try? Data(contentsOf: fileURL) else {
                        psycheLogger.warning("[PsycheImage][MarkdownUI] Data(contentsOf:) FAILED url=\(url.absoluteString) path=\(fileURL.path)")
                        return nil as UIImage?
                    }
                    let fileSize = data.count
                    let img = downsampleImage(data: data, maxPixelSize: 2048)
                    if let img {
                        psycheLogger.info("[PsycheImage][MarkdownUI] decoded url=\(url.absoluteString) dataSize=\(fileSize) imgSize=\(img.size.width)x\(img.size.height)")
                    } else {
                        psycheLogger.warning("[PsycheImage][MarkdownUI] downsample FAILED url=\(url.absoluteString) dataSize=\(fileSize)")
                    }
                    return img
                }.value
                if let image {
                    PsycheMediaCache.shared.setImage(image, for: cacheKey)
                    loadedImage = image
                    psycheLogger.info("[PsycheImage][MarkdownUI] SUCCESS url=\(url.absoluteString) attempt=\(attempt)")
                    notifySizeChangeOnce()
                    return
                }
            } else {
                psycheLogger.warning("[PsycheImage][MarkdownUI] resolve FAILED attempt=\(attempt) url=\(url.absoluteString)")
            }
        }
        psycheLogger.error("[PsycheImage][MarkdownUI] GAVE UP after 6 attempts url=\(url.absoluteString)")
        loadAttempt = 0
    }

    /// Post .psycheAttachmentSizeChanged at most once per view lifetime.
    private func notifySizeChangeOnce() {
        guard !didNotifySizeChange else { return }
        didNotifySizeChange = true
        let urlStr = url?.absoluteString ?? ""
        NotificationCenter.default.post(name: .psycheAttachmentSizeChanged, object: urlStr)
    }
}


// MARK: - psyche:// Image File Preview (from URL handler)

/// Fullscreen image preview loading from a local file URL.
struct PsycheImageFilePreviewView: View {
    let fileURL: URL
    @Environment(\.dismiss) private var dismiss
    @State private var loadedImage: UIImage?

    var body: some View {
        if let image = loadedImage {
            ImagePreviewView(image: image, source: .file(fileURL))
        } else {
            ZStack {
                Color.black.ignoresSafeArea()
                ProgressView()
                    .tint(.white)
            }
            .overlay(alignment: .topLeading) {
                Button { dismiss() } label: {
                    PsycheIconView(systemName: "xmark")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(ChatColors.primaryText)
                        .frame(width: 44, height: 44)
                        .contentShape(Circle())
                        .background(.ultraThinMaterial, in: Circle())
                }
                .padding(.horizontal)
                .padding(.top, 2)
            }
            .onAppear {
                if let data = try? Data(contentsOf: fileURL),
                   let img = UIImage(data: data) {
                    loadedImage = img
                }
            }
        }
    }
}

// MARK: - psyche:// Text/Code Preview

/// File-preview navigation title that toggles between the file's last path component and its full path
/// on tap.
struct PreviewTitleToggle: View {
    let fileURL: URL
    @Binding var showFullPath: Bool

    var body: some View {
        Text(showFullPath ? fileURL.path : fileURL.lastPathComponent)
            .font(.headline)
            .lineLimit(1)
            .truncationMode(.middle)
            .contentShape(Rectangle())
            .onTapGesture { showFullPath.toggle() }
    }
}

/// mtime+size fingerprint of an on-disk file, used to invalidate a preview's load `.task` when the
/// agent rewrites the file in place.
private func filePreviewFingerprint(_ url: URL) -> String {
    let path = url.path
    if let cached = PsycheMediaCache.shared.fingerprint(for: path) {
        return cached
    }
    var st = stat()
    guard stat(path, &st) == 0 else { return url.absoluteString }
    let key = "\(url.absoluteString)|\(st.st_size)|\(st.st_mtimespec.tv_sec).\(st.st_mtimespec.tv_nsec)"
    PsycheMediaCache.shared.setFingerprint(key, for: path)
    return key
}

struct PsycheTextPreviewView: View {
    let fileURL: URL
    @Environment(\.dismiss) private var dismiss
    @State private var text: String = ""
    @State private var isLoading = true
    @State private var showShareSheet = false
    @State private var showFullPath = false

    var body: some View {
        NavigationView {
            ZStack {
                ChatColors.secondaryBg.ignoresSafeArea()
                if isLoading {
                    ProgressView()
                } else {
                    PsycheTextView(text: text)
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: {
                        PsycheIconView(systemName: "xmark.circle.fill")
                            .foregroundStyle(ChatColors.secondaryText)
                    }
                }
                ToolbarItem(placement: .principal) {
                    PreviewTitleToggle(fileURL: fileURL, showFullPath: $showFullPath)
                }
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Button {
                            PrintHelper.printText(text, jobName: fileURL.lastPathComponent)
                        } label: {
                            PsycheLabel(AppLocalized("Print"), icon: .printer)
                        }
                        .disabled(text.isEmpty)
                        Button { showShareSheet = true } label: {
                            PsycheLabel(AppLocalized("Share"), icon: .share)
                        }
                    } label: {
                        PsycheIconView(systemName: "ellipsis.circle")
                    }
                }
            }
            .sheet(isPresented: $showShareSheet) {
                PsycheShareSheet(url: fileURL)
            }
        }
        .task(id: filePreviewFingerprint(fileURL)) {
            await loadFileContent()
        }
    }

    private func loadFileContent() async {
        let url = fileURL
        let content: String = await Task.detached(priority: .userInitiated) {
            guard let data = try? Data(contentsOf: url) else {
                return "Unable to read file."
            }
            return String(data: data, encoding: .utf8)
                ?? String(data: data, encoding: .ascii)
                ?? "Unable to decode file content."
        }.value
        await MainActor.run {
            text = content
            isLoading = false
        }
    }
}

// MARK: - UITextView wrapper (TextKit 2 lazy layout)

private struct PsycheTextView: UIViewRepresentable {
    let text: String

    func makeUIView(context: Context) -> UITextView {
        let textView = UITextView(usingTextLayoutManager: true)
        textView.isEditable = false
        textView.isSelectable = true
        textView.backgroundColor = .clear
        textView.font = .monospacedSystemFont(ofSize: UIFont.preferredFont(forTextStyle: .caption1).pointSize, weight: .regular)
        textView.textColor = .label
        textView.textContainerInset = UIEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
        textView.dataDetectorTypes = []
        return textView
    }

    func updateUIView(_ textView: UITextView, context: Context) {
        if textView.text != text {
            textView.text = text
        }
    }
}

// MARK: - psyche:// Markdown Preview

/// On iPad the default `.sheet` presents as a ~540pt-wide form sheet which wastes most of the screen
/// for long-form markdown.
struct WideSheetSizingModifier: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content.presentationSizing(.page)
        } else {
            content
        }
    }
}

struct PsycheMarkdownPreviewView: View {
    let fileURL: URL
    @Environment(\.dismiss) private var dismiss
    @State private var markdownContent: String = ""
    @State private var isLoading = true
    @State private var showShareSheet = false
    @State private var showFullPath = false

    var body: some View {
        NavigationView {
            ZStack {
                ChatColors.background.ignoresSafeArea()
                if isLoading {
                    ProgressView()
                } else {
                    PaginatedMarkdownView(markdown: markdownContent)
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: {
                        PsycheIconView(systemName: "xmark.circle.fill")
                            .foregroundStyle(ChatColors.secondaryText)
                    }
                }
                ToolbarItem(placement: .principal) {
                    PreviewTitleToggle(fileURL: fileURL, showFullPath: $showFullPath)
                }
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Button {
                            PrintHelper.printText(markdownContent, jobName: fileURL.lastPathComponent)
                        } label: {
                            PsycheLabel(AppLocalized("Print"), icon: .printer)
                        }
                        .disabled(markdownContent.isEmpty)
                        Button { showShareSheet = true } label: {
                            PsycheLabel(AppLocalized("Share"), icon: .share)
                        }
                        Button {
                            VoiceOutputPlayer.shared.stopAll()
                            VoiceOutputPlayer.shared.enqueueSegmented(markdownContent, sessionId: VoiceOutputPlayer.manualOwnerId)
                        } label: {
                            PsycheLabel(AppLocalized("Read Aloud"), icon: .speakerQuiet)
                        }
                        .disabled(markdownContent.isEmpty)
                    } label: {
                        PsycheIconView(systemName: "ellipsis.circle")
                    }
                }
            }
            .sheet(isPresented: $showShareSheet) {
                PsycheShareSheet(url: fileURL)
            }
        }
        .modifier(WideSheetSizingModifier())
        .task(id: filePreviewFingerprint(fileURL)) {
            await loadFileContent()
        }
    }

    private func loadFileContent() async {
        let url = fileURL
        let content: String = await Task.detached(priority: .userInitiated) {
            (try? String(contentsOf: url, encoding: .utf8)) ?? "Unable to read file."
        }.value
        await MainActor.run {
            markdownContent = content
            isLoading = false
        }
    }
}

// MARK: - psyche:// HTML Preview

struct PsycheHTMLPreviewView: View {
    let fileURL: URL
    var onExpand: ((WebViewHolder) -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @AppStorage("appearanceMode") private var appearanceMode: Int = 0
    @StateObject private var holder: WebViewHolder
    @State private var showShareSheet = false
    @State private var showAddToHomeSheet = false
    @State private var desktopMode: Bool = false

    @State private var showFullPath = false

    init(fileURL: URL, sessionId: String? = nil, onExpand: ((WebViewHolder) -> Void)? = nil) {
        self.fileURL = fileURL
        self.onExpand = onExpand
        _holder = StateObject(wrappedValue: WebViewHolder(url: fileURL, localFile: true, sessionId: sessionId))
    }

    var body: some View {
        NavigationView {
            ReusableWebView(webView: holder.webView)
                .onAppear { holder.startIfNeeded() }
                .ignoresSafeArea()
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button { dismiss() } label: {
                            PsycheIconView(systemName: "xmark.circle.fill")
                                .foregroundStyle(ChatColors.secondaryText)
                        }
                    }
                    ToolbarItem(placement: .principal) {
                        let label = showFullPath
                            ? fileURL.path
                            : (holder.pageTitle.isEmpty ? fileURL.lastPathComponent : holder.pageTitle)
                        Text(label)
                            .font(.headline)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .contentShape(Rectangle())
                            .onTapGesture { showFullPath.toggle() }
                    }
                    ToolbarItem(placement: .primaryAction) {
                        WebPreviewMoreMenu(
                            url: fileURL,
                            holder: holder,
                            allowOpenInSafari: false,
                            desktopMode: $desktopMode,
                            showShareSheet: $showShareSheet,
                            onExpand: { onExpand?(holder) },
                            onAddToHomeScreen: { showAddToHomeSheet = true }
                        )
                    }
                }
                .sheet(isPresented: $showShareSheet) {
                    PsycheShareSheet(url: fileURL)
                }
                .sheet(isPresented: $showAddToHomeSheet) {
                    WebAppAddToHomeSheet(htmlURL: fileURL,
                                      sourceSessionId: AIChatViewModel.activeSessionId)
                }
        }
        .presentationDetents([.large])
        .modifier(WideSheetSizingModifier())
        .presentationDragIndicator(.hidden)
        .preferredColorScheme(appearanceMode == 1 ? .light : appearanceMode == 2 ? .dark : nil)
    }
}


// MARK: - psyche:// Document Preview

