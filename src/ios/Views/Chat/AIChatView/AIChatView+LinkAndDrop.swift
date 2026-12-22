//
//  AIChatView+LinkAndDrop.swift
//  Psyche
//

import AVFoundation
import AVKit
import Combine
import GameController
import PhotosUI
import QuickLook
import QuickLook
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import WebKit

private let psycheLogger = AppLogger(category: "PsycheURL")

extension AIChatView {
    private static let markdownImageRegex = try? NSRegularExpression(pattern: #"!\[([^\]]*)\]\(([^)\s]+)\)"#)

    // MARK: - Input Bar

    // MARK: - Drag & Drop Import

    /// Handle items dropped onto the chat from outside the app (Files, Photos, Safari, etc.).
    func dismissAllOwnedImmersiveCovers() {
        if previewImageFile != nil { previewImageFile = nil }
        if imageGallery != nil { imageGallery = nil }
        if previewVideoFile != nil { previewVideoFile = nil }
        if fullBrowserURL != nil { fullBrowserURL = nil }
        if showTerminal { showTerminal = false }
        if showCamera { showCamera = false }
        if previewAudioFile != nil { previewAudioFile = nil }
        if previewTextFile != nil { previewTextFile = nil }
        if previewMarkdownFile != nil { previewMarkdownFile = nil }
        if previewHTMLFile != nil { previewHTMLFile = nil }
        if previewDocumentFile != nil { previewDocumentFile = nil }
        if shareFile != nil { shareFile = nil }
        if safariURL != nil { safariURL = nil }
        if shareRequest != nil { shareRequest = nil }
        if showFileBrowser { showFileBrowser = false }
        if showBrowserSheet { showBrowserSheet = false }
        if showTokenUsage { showTokenUsage = false }
        if showPhotoPicker { showPhotoPicker = false }
        if showDocumentPicker { showDocumentPicker = false }
        if titlePillEditSession != nil { titlePillEditSession = nil }
    }

    func handleMarkdownImageTap(_ note: Notification) {
        guard let info = note.userInfo,
              let tappedMessageId = info[MarkdownImageTapRouter.messageIdKey] as? UUID,
              let tappedSource = info[MarkdownImageTapRouter.sourceURLKey] as? String
        else { return }

        let imagePattern = Self.markdownImageRegex
        struct MarkdownImageRef {
            let messageId: UUID
            let source: String
            let title: String
        }
        var refs: [MarkdownImageRef] = []
        for message in vm.messages {
            guard message.role == .assistant else { continue }
            for block in message.blocks {
                guard case .text = block.kind else { continue }
                let content = block.content as NSString
                let range = NSRange(location: 0, length: content.length)
                imagePattern?.enumerateMatches(in: block.content, options: [], range: range) { match, _, _ in
                    guard let match, match.numberOfRanges >= 3 else { return }
                    let src = content.substring(with: match.range(at: 2))
                    let alt = content.substring(with: match.range(at: 1))
                    let ext = (URL(string: src)?.pathExtension ?? (src as NSString).pathExtension).lowercased()
                    if psycheVideoExtensions.contains(ext) || psycheAudioExtensions.contains(ext) { return }
                    let title = alt.isEmpty ? ((src as NSString).lastPathComponent) : alt
                    refs.append(MarkdownImageRef(messageId: message.id, source: src, title: title))
                }
            }
        }
        guard !refs.isEmpty else { return }

        let startIndex: Int = {
            if let i = refs.firstIndex(where: { $0.messageId == tappedMessageId && $0.source == tappedSource }) {
                return i
            }
            if let i = refs.firstIndex(where: { $0.source == tappedSource }) {
                return i
            }
            return 0
        }()

        let items: [GalleryItem] = refs.enumerated().map { (index, ref) in
            let canonical = ImageAttachment.canonicalizeMarkdownImageSource(ref.source)
            let fpKey = psycheMediaCacheKey(for: canonical)
            return GalleryItem(
                id: "\(index)|\(ref.messageId)|\(fpKey)",
                title: ref.title,
                load: { await Self.loadMarkdownImage(source: canonical, fingerprintKey: fpKey) },
                source: .markdown(canonical)
            )
        }
        imageGallery = GalleryPresentation(items: items, startIndex: startIndex)
    }

    /// Load a markdown image source (already canonicalized to psyche:// or http(s)://) off the main thread.
    private static func loadMarkdownImage(source: String, fingerprintKey: String) async -> UIImage? {
        let cacheKey = "gallery:\(fingerprintKey)"
        if let cached = NativeMediaImageCache.shared.image(for: cacheKey) {
            return cached
        }
        guard let url = URL(string: source) else { return nil }
        let img: UIImage?
        if url.scheme == "psyche" {
            guard let fileURL = resolvePsycheFileURLCached(url: url),
                  let data = try? Data(contentsOf: fileURL) else { return nil }
            img = downsampleImageData(data, maxPixelSize: 2048)
        } else {
            guard let (data, _) = try? await URLSession.shared.data(from: url) else { return nil }
            img = downsampleImageData(data, maxPixelSize: 2048)
        }
        if let img { NativeMediaImageCache.shared.set(img, for: cacheKey) }
        return img
    }

    func handlePsycheURLTap(_ url: URL) -> OpenURLAction.Result {
        if let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" {
            withAnimation { safariURL = url }
            return .handled
        }
        guard url.scheme == "psyche" else { return .systemAction }

        if url.host == "open_terminal" {
            let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
            let initCmd = comps?.queryItems?.first(where: { $0.name == "init_command" })?.value
            let dl = DeepLinkCoordinator.shared
            dl.terminalInitCommand = initCmd
            dl.showTerminal = true
            return .handled
        }
        if url.host == "views" && url.path == "/alarm" {
            DeepLinkCoordinator.shared.showAlarmList = true
            return .handled
        }
        if url.host == "settings" {
            DeepLinkRouter.handle(url: url, shareCoordinator: shareCoordinator)
            return .handled
        }
        if let fileURL = resolvePsycheFileURL(url: url, sessionId: vm.sessionId) {
            let ext = url.pathExtension.lowercased()
            if url.hasDirectoryPath {
                openPsycheFolderOrShare(url: url, fileURL: fileURL)
                return .handled
            }
            withAnimation {
                if psycheImageExtensions.contains(ext) {
                    previewImageFile = fileURL
                } else if psycheVideoExtensions.contains(ext) {
                    previewVideoFile = fileURL
                } else if psycheAudioExtensions.contains(ext) {
                    previewAudioFile = fileURL
                } else if psycheMarkdownExtensions.contains(ext) {
                    previewMarkdownFile = fileURL
                } else if psycheTextExtensions.contains(ext) {
                    previewTextFile = fileURL
                } else if psycheHTMLExtensions.contains(ext) {
                    previewHTMLFile = fileURL
                } else if psycheDocumentExtensions.contains(ext) {
                    previewDocumentFile = fileURL
                } else {
                    openPsycheFolderOrShare(url: url, fileURL: fileURL)
                }
            }
        } else {
            let name = url.lastPathComponent.removingPercentEncoding ?? url.lastPathComponent
            missingPsycheFileName = name.isEmpty ? url.absoluteString : name
        }
        return .handled
    }

    /// Open a folder link in the in-app file browser, or share it when it turns out to be a file.
    private func openPsycheFolderOrShare(url: URL, fileURL: URL) {
        Task { @MainActor in
            let isDirectory = await Task.detached(priority: .userInitiated) { () -> Bool in
                var isDir: ObjCBool = false
                return FileManager.default.fileExists(atPath: fileURL.path, isDirectory: &isDir) && isDir.boolValue
            }.value
            if isDirectory {
                let (root, label) = psycheFolderBrowseRoot(url: url, resolved: fileURL, sessionId: vm.sessionId)
                psycheLogger.info("[PsycheLink] folder \(url.absoluteString) → browser root=\(root.path) label=\(label)")
                browsePsycheFolder = PsycheFolderBrowseTarget(root: root, folder: fileURL, label: label)
            } else {
                withAnimation { shareFile = fileURL }
            }
        }
    }

    func handleDropProviders(_ providers: [NSItemProvider]) {
        psycheLogger.info("[Drop] handleDropProviders called with \(providers.count) provider(s)")
        for (index, provider) in providers.enumerated() {
            let types = provider.registeredTypeIdentifiers
            psycheLogger.info("[Drop] provider[\(index)] types=\(types) suggestedName=\(provider.suggestedName ?? "nil")")

            let hasFileType = types.contains { id in
                guard let ut = UTType(id) else { return false }
                return ut.conforms(to: .fileURL) || ut.conforms(to: .image)
                    || ut.conforms(to: .movie) || ut.conforms(to: .pdf)
                    || (ut.conforms(to: .data) && !ut.conforms(to: .plainText))
            }
            let hasFileName = provider.suggestedName.map {
                !($0 as NSString).pathExtension.isEmpty
            } ?? false

            psycheLogger.info("[Drop] provider[\(index)] hasFileType=\(hasFileType) hasFileName=\(hasFileName)")

            guard hasFileType || hasFileName else {
                psycheLogger.info("[Drop] provider[\(index)] SKIPPED — no file type or filename")
                continue
            }

            let hasFileURL = provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier)
            let canLoadImage = provider.canLoadObject(ofClass: UIImage.self)
            psycheLogger.info("[Drop] provider[\(index)] hasFileURL=\(hasFileURL) canLoadImage=\(canLoadImage)")

            if hasFileURL {
                provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier) { item, error in
                    if let error {
                        psycheLogger.error("[Drop] provider[\(index)] loadItem fileURL error: \(error.localizedDescription)")
                        return
                    }
                    guard let data = item as? Data,
                          let url = URL(dataRepresentation: data, relativeTo: nil) else {
                        psycheLogger.error("[Drop] provider[\(index)] loadItem fileURL failed to parse — item type: \(type(of: item))")
                        return
                    }
                    psycheLogger.info("[Drop] provider[\(index)] fileURL loaded: \(url.path)")
                    DispatchQueue.main.async { vm.addFileAttachment(from: url) }
                }
                continue
            }
            if canLoadImage {
                provider.loadObject(ofClass: UIImage.self) { item, error in
                    if let error {
                        psycheLogger.error("[Drop] provider[\(index)] loadObject UIImage error: \(error.localizedDescription)")
                        return
                    }
                    guard let image = item as? UIImage else {
                        psycheLogger.error("[Drop] provider[\(index)] loadObject UIImage returned nil")
                        return
                    }
                    psycheLogger.info("[Drop] provider[\(index)] UIImage loaded: \(image.size)")
                    DispatchQueue.main.async { vm.addImageAttachment(image) }
                }
                continue
            }
            if let contentType = types.first(where: { id in
                guard let ut = UTType(id) else { return false }
                return ut.conforms(to: .data)
            }) {
                psycheLogger.info("[Drop] provider[\(index)] fallback loadFileRepresentation contentType=\(contentType)")
                provider.loadFileRepresentation(forTypeIdentifier: contentType) { url, error in
                    if let error {
                        psycheLogger.error("[Drop] provider[\(index)] loadFileRepresentation error: \(error.localizedDescription)")
                        return
                    }
                    guard let url else {
                        psycheLogger.error("[Drop] provider[\(index)] loadFileRepresentation returned nil URL")
                        return
                    }
                    let tmp = FileManager.default.temporaryDirectory
                        .appendingPathComponent(UUID().uuidString.prefix(8) + "_" + url.lastPathComponent)
                    do {
                        try FileManager.default.copyItem(at: url, to: tmp)
                        psycheLogger.info("[Drop] provider[\(index)] file copied to: \(tmp.path)")
                        DispatchQueue.main.async { vm.addFileAttachment(from: tmp) }
                    } catch {
                        psycheLogger.error("[Drop] provider[\(index)] copyItem failed: \(error.localizedDescription)")
                    }
                }
                continue
            }
            psycheLogger.info("[Drop] provider[\(index)] NO handler matched — dropped")
        }
    }
}
