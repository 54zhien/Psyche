import Kingfisher
import SwiftUI

enum ChatImageLoader {
    static let autoLoadKey = "privacy.autoLoadRemoteChatImages"
    static var autoLoad: Bool { UserDefaults.standard.bool(forKey: autoLoadKey) }
    private static let manager: KingfisherManager = {
        let cache = ImageCache(name: "PsycheRemoteChat")
        cache.diskStorage.config.sizeLimit = 128 * 1024 * 1024
        cache.memoryStorage.config.totalCostLimit = 32 * 1024 * 1024
        return KingfisherManager(downloader: .default, cache: cache)
    }()

    static func clearCache() async {
        await manager.cache.clearCache()
        NativeMediaImageCache.shared.clear()
    }

    static func isRemote(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "https" || url.scheme?.lowercased() == "http"
    }

    static func permitsDiskCache(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "https" && url.user == nil && url.password == nil
            && url.query == nil && url.fragment == nil
    }

    /// A distinct processor key keeps the small inline bitmap out of the zoom viewer.
    static func load(_ url: URL, inlineScale: CGFloat? = nil) async throws -> UIImage {
        guard isRemote(url) else { throw URLError(.unsupportedURL) }
        try Task.checkCancellation()
        var options: KingfisherOptionsInfo = [.backgroundDecode, .memoryCacheExpiration(.seconds(300))]
        if let inlineScale {
            options.append(.processor(InlineImageProcessor(scale: inlineScale)))
        }
        if permitsDiskCache(url) {
            options.append(.diskCacheExpiration(.days(7)))
        } else {
            options += [.cacheMemoryOnly, .fromMemoryCacheOrRefresh]
        }
        let result = try await manager.retrieveImage(with: url, options: options)
        try Task.checkCancellation()
        return result.image
    }

    private struct InlineImageProcessor: ImageProcessor {
        let scale: CGFloat
        var identifier: String { "psyche.inline.v1.\(scale)" }

        func process(item: ImageProcessItem, options: KingfisherParsedOptionsInfo) -> UIImage? {
            switch item {
            case .image(let image): return image
            case .data(let data):
                return downsampleImageData(data, maxPixelSize: displayTargetPixels(for: data, screenScale: scale))
            }
        }
    }
}

struct RemoteChatImage<Content: View>: View {
    let url: URL
    @ViewBuilder let content: (AsyncImagePhase) -> Content
    @Environment(\.displayScale) private var scale
    @State private var phase = AsyncImagePhase.empty
    @State private var approvedURL: URL?
    @AppStorage(ChatImageLoader.autoLoadKey) private var autoLoad = false

    var body: some View {
        if ChatImageLoader.isRemote(url), !autoLoad, approvedURL != url {
            Button {
                approvedURL = url
            } label: {
                Label(AppLocalized("Load image") + " · " + (url.host ?? ""), systemImage: "photo")
                    .lineLimit(2)
            }
        } else if ChatImageLoader.isRemote(url) {
            content(phase)
                .task(id: url) {
                    phase = .empty
                    do {
                        let image = try await ChatImageLoader.load(url, inlineScale: scale)
                        if !Task.isCancelled { phase = .success(Image(uiImage: image)) }
                    } catch {
                        if !Task.isCancelled { phase = .failure(error) }
                    }
                }
        } else {
            AsyncImage(url: url, content: content)
        }
    }
}
