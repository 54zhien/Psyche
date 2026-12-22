//
//  SelectableMarkdownView.swift
//  Psyche
//

import AVFoundation
import Combine
import CoreText
import Photos
import SwiftUI
import UIKit

// MARK: - SelectableMarkdownView (UIViewRepresentable)

/// SwiftUI wrapper for the UITextView-based selectable Markdown renderer.
struct SelectableMarkdownView: UIViewRepresentable {
    let markdown: String
    var cachedContent: MarkdownContent?
    var cachedAttributedString: NSAttributedString?
    /// Optional owning assistant message id.
    var messageId: UUID?
    /// Optional block identity for table slot-cache keying.
    var blockId: UUID?
    /// Called when the user taps a blank (non-link, non-code) area of the text view.
    var onTapBlank: ((CGPoint) -> Void)?
    /// [#414] Gate for `onTapBlank` - see SelectableMarkdownTextView.blankTapEligible.
    var blankTapEligible: (() -> Bool)? = nil
    /// Called when the user picks "Share…" from the text selection menu.
    var onShareMessages: (() -> Void)?
    /// "Read from Start" (whole reply) via Psyche TTS.
    var onReadAloud: (() -> Void)?
    /// "Read Selection" (selected text) via Psyche TTS.
    var onSpeakText: ((String) -> Void)?
    @Environment(\.openURL) private var openURL
    /// Search highlights of the chat this block belongs to (nil outside the message list) and whether the
    /// row is dimmed.
    @Environment(\.chatSearchHighlights) private var searchHighlights
    @Environment(\.chatSearchDimmed) private var searchDimmed

    func makeCoordinator() -> Coordinator {
        let coord = Coordinator()
        if let mid = messageId, let existing = SelectableMarkdownView.rendererCache[mid] {
            coord.renderer = existing
            SelectableMarkdownView.touchRenderer(mid)
        } else if let mid = messageId {
            SelectableMarkdownView.rendererCache[mid] = coord.renderer
            SelectableMarkdownView.touchRenderer(mid)
        }
        return coord
    }

    /// [TableIdentityFix] Per-message renderer cache.
    @MainActor private static var rendererCache: [UUID: MarkdownNSRenderer] = [:]

    /// LRU order for `rendererCache`, oldest first.
    @MainActor private static var rendererLRU: [UUID] = []

    /// Renderers kept resident.
    @MainActor private static let rendererCacheCap = 80

    /// The renderer a coordinator for `messageId` adopts in `makeCoordinator`, created and cached here if
    /// there is none yet.
    @MainActor
    static func sharedRenderer(for messageId: UUID) -> MarkdownNSRenderer {
        if let existing = rendererCache[messageId] {
            touchRenderer(messageId)
            return existing
        }
        let renderer = Coordinator().renderer
        rendererCache[messageId] = renderer
        touchRenderer(messageId)
        return renderer
    }

    /// Record a renderer as most-recently-used and trim the tail.
    @MainActor
    private static func touchRenderer(_ id: UUID) {
        if let i = rendererLRU.firstIndex(of: id) { rendererLRU.remove(at: i) }
        rendererLRU.append(id)
        while rendererLRU.count > rendererCacheCap, let oldest = rendererLRU.first {
            rendererLRU.removeFirst()
            rendererCache.removeValue(forKey: oldest)
        }
    }

    /// Drop one message's renderer.
    @MainActor
    static func dropRenderer(for messageId: UUID) {
        guard rendererCache.removeValue(forKey: messageId) != nil else { return }
        if let i = rendererLRU.firstIndex(of: messageId) { rendererLRU.remove(at: i) }
    }

    /// Drop every cached renderer.
    @MainActor
    static func dropAllRenderers() -> Int {
        let n = rendererCache.count
        rendererCache.removeAll()
        rendererLRU.removeAll()
        return n
    }

    func makeUIView(context: Context) -> SelectableMarkdownTextView {
        let textView = SelectableMarkdownTextView()
        textView.delegate = context.coordinator
        textView.setContentHuggingPriority(.required, for: .vertical)
        textView.setContentCompressionResistancePriority(.required, for: .vertical)
        context.coordinator.lastMarkdown = ""
        context.coordinator.openURL = openURL
        textView.onTapBlank = onTapBlank
        textView.blankTapEligible = blankTapEligible
        textView.onShareMessages = onShareMessages
        textView.onReadAloud = onReadAloud
        textView.onSpeakText = onSpeakText
        textView.onSearchInChat = searchHighlights?.openSearch
        #if DEBUG
        let rId = String(ObjectIdentifier(context.coordinator.renderer).hashValue & 0xFFFFFF, radix: 16)
        AppLogger(category: "MarkdownRenderer").info("[MK-VIEW] new textView rnd=\(rId)")
        if ScrollMetricsRecorder.shared.isEnabled {
            ScrollMetricsRecorder.shared.record(kind: "mkv", key: Self.diagId(textView),
                note: "coord=\(Self.diagId(context.coordinator)) mid=\(messageId.map { String($0.uuidString.prefix(8)) } ?? "-") blk=\(blockId.map { String($0.uuidString.prefix(8)) } ?? "-") len=\(markdown.count)")
        }
        #endif
        return textView
    }

    #if DEBUG
    static func diagId(_ object: AnyObject) -> String {
        String(UInt(bitPattern: ObjectIdentifier(object).hashValue) & 0xFFFFFF, radix: 16)
    }

    static func dismantleUIView(_ uiView: SelectableMarkdownTextView, coordinator: Coordinator) {
        if ScrollMetricsRecorder.shared.isEnabled {
            ScrollMetricsRecorder.shared.record(kind: "dsm", a: uiView.window == nil ? 0 : 1, key: diagId(uiView),
                note: "coord=\(diagId(coordinator))")
        }
    }

    #endif

    func updateUIView(_ textView: SelectableMarkdownTextView, context: Context) {
        let updateStart = CFAbsoluteTimeGetCurrent()
        context.coordinator.openURL = openURL
        textView.onTapBlank = onTapBlank
        textView.blankTapEligible = blankTapEligible
        textView.onShareMessages = onShareMessages
        textView.onReadAloud = onReadAloud
        textView.onSpeakText = onSpeakText
        textView.onSearchInChat = searchHighlights?.openSearch
        textView.bindSearchHighlight(
            center: searchHighlights,
            key: messageId.flatMap { mid in blockId.map { ChatSearchUnitKey(messageId: mid, blockId: $0, field: .body) } },
            dimmed: searchDimmed)

        let currentFontSize = FontSettings.shared.scaledMessage(16.5)
        let fontChanged = context.coordinator.lastFontSize != currentFontSize

        let imgCacheN = context.coordinator.renderer.imageAttachmentCache.count
        if imgCacheN > 0 {
            let prevLen = context.coordinator.lastMarkdown.count
            let curLen = markdown.count
            let isAppend = curLen > prevLen && markdown.hasPrefix(context.coordinator.lastMarkdown)
            AppLogger(category: "AttachHotPath").info("[UPD] entry imgCache=\(imgCacheN) prevLen=\(prevLen) curLen=\(curLen) Δ\(curLen - prevLen) appendOnly=\(isAppend ? 1 : 0) fontChanged=\(fontChanged ? 1 : 0)")
        }

        let _curW = textView.textContainer.size.width
        let _prevW = context.coordinator.lastRenderedWidth
        let _widthChanged = _curW > 1 && _prevW > 1 && abs(_curW - _prevW) > 0.5
        if _widthChanged && markdown == context.coordinator.lastMarkdown && !fontChanged {
            context.coordinator.fadeAnimator.cancelAll()
            if let storage = textView.textStorage as? NSTextStorage, storage.length > 0 {
                var ranges: [NSRange] = []
                storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length), options: []) { value, range, _ in
                    if let table = value as? TableAttachment {
                        table.invalidateCachedLayoutForWidthChange()
                        ranges.append(range)
                    }
                }
                if !ranges.isEmpty, let lm = textView.layoutManager as? PsycheLayoutManager {
                    for r in ranges {
                        lm.invalidateLayout(forCharacterRange: r, actualCharacterRange: nil)
                    }
                }
            }
            context.coordinator.cachedSizes.removeAll(keepingCapacity: true)
            textView.updateAttachmentViews()
            textView.invalidateIntrinsicContentSize()
            textView.setNeedsLayout()
            textView.invalidateCellSizeIfNeeded()
        }
        if _curW > 1 {
            context.coordinator.lastRenderedWidth = _curW
        }
        guard markdown != context.coordinator.lastMarkdown || fontChanged else {
            let shouldRecover = textView.window != nil
                && textView.needsAttachmentRecovery
                && !textView.hasScheduledRecoveryForCurrentContent

            if shouldRecover {
                textView.hasScheduledRecoveryForCurrentContent = true
                DispatchQueue.main.async { [weak textView] in
                    guard let textView, textView.window != nil else { return }
                    textView.updateAttachmentViews()
                    textView.invalidateIntrinsicContentSize()
                    textView.setNeedsDisplay()
                    textView.setNeedsLayout()
                }
            }
            if !markdown.isEmpty && (textView.attributedText?.length ?? 0) == 0 {
                AppLogger(category: "StreamDiag").info("[RENDER] ⚠️ EMPTY-DESPITE-MATCH markdown len=\(markdown.count) lastMarkdown len=\(context.coordinator.lastMarkdown.count) attrText len=\(textView.attributedText?.length ?? 0) window=\(textView.window != nil) — CELL APPEARS EMPTY")
            }
            return
        }

        let appState = UIApplication.shared.applicationState
        let inactiveDuration: TimeInterval = appState == .inactive
            ? (context.coordinator.inactiveEnteredAt.map { Date().timeIntervalSince($0) } ?? 0)
            : 0
        let shouldDefer: Bool = {
            switch appState {
            case .background: return true
            case .inactive: return inactiveDuration >= 30.0
            default: return false
            }
        }()
        if shouldDefer {
            context.coordinator.deferRender(markdown) { [weak textView] in
                guard let textView else { return }
                context.coordinator.lastRenderedContentHash = nil
                self.updateUIView(textView, context: context)
            }
            return
        }
        let oldMarkdown = context.coordinator.lastMarkdown
        context.coordinator.lastMarkdown = markdown

        if fontChanged {
            context.coordinator.renderer.updateFontSize(currentFontSize)
            context.coordinator.lastFontSize = currentFontSize
            context.coordinator.lastRenderedContentHash = nil
            context.coordinator.renderer.mathAttachmentCache.removeAll()
            textView.clearAllAttachmentViews()
        }

        let contentId = blockId ?? messageId
        let previousContentId = context.coordinator.lastContentId
        context.coordinator.lastContentId = contentId
        let isDifferentContent = contentId != nil
            && previousContentId != nil
            && contentId != previousContentId

        let isContentRewrite = !oldMarkdown.isEmpty
            && !markdown.hasPrefix(oldMarkdown)
            && !isDifferentContent
        if isDifferentContent {
            context.coordinator.fadeAnimator.cancelAll()
            textView.clearAllAttachmentViews()
            context.coordinator.lastRenderedContentHash = nil
        }
        if isContentRewrite {
            context.coordinator.fadeAnimator.cancelAll()
            let imgN = context.coordinator.renderer.imageAttachmentCache.count
            let vidN = context.coordinator.renderer.videoAttachmentCache.count
            let audN = context.coordinator.renderer.audioAttachmentCache.count
            let codeN = context.coordinator.renderer.codeBlockAttachmentCache.count
            let tailOld = String(oldMarkdown.suffix(40)).replacingOccurrences(of: "\n", with: "⏎")
            let headNew = String(markdown.prefix(40)).replacingOccurrences(of: "\n", with: "⏎")
            let idStr = contentId?.uuidString.prefix(8) ?? "nil"
            AppLogger(category: "AttachHotPath").info("[CACHE-WIPE] contentRewrite id=\(idStr) sameId=true — clearing img=\(imgN) vid=\(vidN) aud=\(audN) code=\(codeN) oldLen=\(oldMarkdown.count) newLen=\(markdown.count) oldTail=\"\(tailOld)\" newHead=\"\(headNew)\"")
            let renderer = context.coordinator.renderer
            renderer.imageAttachmentCache.removeAll()
            renderer.videoAttachmentCache.removeAll()
            renderer.audioAttachmentCache.removeAll()
            renderer.codeBlockAttachmentCache.removeAll()
            renderer.codeBlockContentHashes.removeAll()
            renderer.mathAttachmentCache.removeAll()
            textView.clearAllAttachmentViews()
        }

        let prepStart = CFAbsoluteTimeGetCurrent()
        let _isFinalised = cachedAttributedString != nil || cachedContent != nil
        let _splitForUpdate = _isFinalised ? (prefix: markdown, plainSuffix: "") : splitStreamingTableTail(markdown)
        let _hasPlainSuffix = !_splitForUpdate.plainSuffix.isEmpty
        let prepared = prepareMarkdownForRender(_splitForUpdate.prefix)
        let content = (_hasPlainSuffix ? nil : cachedContent) ?? MarkdownContent(prepared)
        let prepElapsed = (CFAbsoluteTimeGetCurrent() - prepStart) * 1000
        let imageMatches = markdown.ranges(of: /!\[([^\]]*)\]\(([^)]+)\)/)
        if !imageMatches.isEmpty {
            for match in imageMatches {
                let matchStr = String(markdown[match])
                imgLogger.info("[PsycheImage][StreamParse] image markdown found: \(matchStr)")
            }
            let imageBlockCount = content.blocks.flatMap { Self.collectImageNodes(from: $0) }.count
            if imageBlockCount > 0 {
                imgLogger.info("[PsycheImage][StreamParse] parsed \(imageBlockCount) image node(s) from \(content.blocks.count) block(s), markdownLen=\(markdown.count)")
            }
        }

        var hasher = Hasher()
        hasher.combine(cachedContent != nil ? cachedContent!.blocks.hashValue : markdown.hashValue)
        hasher.combine(FontSettings.shared.scaledMessage(16.5))
        let contentHash: Int = hasher.finalize()
        if contentHash == context.coordinator.lastRenderedContentHash {
            if !markdown.isEmpty && (textView.attributedText?.length ?? 0) == 0 {
                AppLogger(category: "StreamDiag").info("[RENDER] ⚠️ HASH-MATCH-BUT-EMPTY markdown len=\(markdown.count) hash=\(contentHash) attrText len=0 — SKIPPING RENDER OF NON-EMPTY CONTENT")
            }
            if textView.textContainer.size.width > 1 {
                textView.updateAttachmentViews()
            }
            return
        }
        #if DEBUG
        if cachedContent != nil || cachedAttributedString != nil {
            let prev = context.coordinator.lastRenderedContentHash
            let usingBlocks = cachedContent != nil
            AppLogger(category: "MarkdownRenderer").info("[RND-MISS] hash=\(contentHash) prev=\(prev.map(String.init) ?? "nil") src=\(usingBlocks ? "blocks" : "markdown") hasPlainSuffix=\(_hasPlainSuffix) fontChanged=\(fontChanged) mdLen=\(markdown.count)")
        }
        #endif
        context.coordinator.lastRenderedContentHash = contentHash

        let renderStart = CFAbsoluteTimeGetCurrent()
        let renderer = context.coordinator.renderer
        let attributed: NSAttributedString
        let usedCache: Bool
        let prebuiltHasTable: Bool = {
            guard let prebuilt = cachedAttributedString, prebuilt.length > 0 else { return false }
            var found = false
            prebuilt.enumerateAttribute(.attachment, in: NSRange(location: 0, length: prebuilt.length), options: []) { value, _, stop in
                if value is TableAttachment {
                    found = true
                    stop.pointee = true
                }
            }
            return found
        }()
        if let prebuilt = cachedAttributedString, !fontChanged, !prebuiltHasTable, !_hasPlainSuffix {
            attributed = prebuilt
            usedCache = true
        } else {
            renderer.messageId = messageId
            renderer.blockId = blockId
            let renderedBody = autoreleasepool {
                renderer.render(blocks: content.blocks)
            }
            if _hasPlainSuffix {
                let mut = NSMutableAttributedString(attributedString: renderedBody)
                let suffixAttrs: [NSAttributedString.Key: Any] = [
                    .font: UIFont.systemFont(ofSize: FontSettings.shared.scaledMessage(16.5)),
                    .foregroundColor: UIColor.label,
                ]
                mut.append(NSAttributedString(string: _splitForUpdate.plainSuffix, attributes: suffixAttrs))
                attributed = mut
            } else {
                attributed = renderedBody
            }
            usedCache = false
        }
        attributed.enumerateAttribute(.attachment,
                                      in: NSRange(location: 0, length: attributed.length),
                                      options: []) { value, _, _ in
            guard let att = value as? ImageAttachment else { return }
            if let messageId { att.messageId = messageId }
            if let loadedFp = att.loadedFingerprint {
                let currentFp = psycheMediaCacheKey(for: att.source)
                if loadedFp != currentFp {
                    imgLogger.info("[PsycheImage][CachedAttr] FINGERPRINT CHANGED src=\(att.source) old=\(loadedFp) new=\(currentFp) — invalidating cached image")
                    att.invalidateLoadedImage()
                }
            }
        }
        let renderElapsed = (CFAbsoluteTimeGetCurrent() - renderStart) * 1000

        let assignStart = CFAbsoluteTimeGetCurrent()
        var fadeRevealRange: NSRange? = nil
        if let oldStorage = textView.textStorage as? NSTextStorage,
           oldStorage.length > 0,
           attributed.length > oldStorage.length {
            let oldLen = oldStorage.length
            let oldStr = oldStorage.string as NSString
            let newStr = attributed.string as NSString
            if newStr.length >= oldLen,
               newStr.substring(to: oldLen) == (oldStr as String) {
                fadeRevealRange = NSRange(location: oldLen, length: attributed.length - oldLen)
            }
        }

        var fastPathTaken = false
        var newAttachInTail = 0
        if let oldStorage = textView.textStorage as? NSTextStorage,
           oldStorage.length > 0,
           attributed.length > oldStorage.length {
            let prefixLen = oldStorage.length
            let newPrefix = attributed.attributedSubstring(from: NSRange(location: 0, length: prefixLen))
            let _oldPrefix = oldStorage.attributedSubstring(from: NSRange(location: 0, length: prefixLen))
            if Self.prefixesEqualIgnoringFontSubstitution(newPrefix, _oldPrefix) {
                let tailRange = NSRange(location: prefixLen, length: 0)
                let tail = attributed.attributedSubstring(from: NSRange(location: prefixLen, length: attributed.length - prefixLen))
                tail.enumerateAttribute(.attachment, in: NSRange(location: 0, length: tail.length), options: []) { v, _, _ in
                    if v != nil { newAttachInTail += 1 }
                }
                oldStorage.beginEditing()
                oldStorage.replaceCharacters(in: tailRange, with: tail)
                oldStorage.endEditing()
                fastPathTaken = true
            }
        }
        if !fastPathTaken {
            textView.attributedText = attributed
        }

        if let revealRange = fadeRevealRange,
           let liveStorage = textView.textStorage as? NSTextStorage {
            context.coordinator.fadeTextView = textView
            context.coordinator.fadeAnimator.scheduleAnimation(for: revealRange, in: liveStorage)
        }
        let assignElapsed = (CFAbsoluteTimeGetCurrent() - assignStart) * 1000
        textView.rawMarkdown = markdown
        textView.resetAttachmentRecoveryState()
        StreamingHangLogger.shared.recordAssignedText(
            messageId: messageId,
            markdown: markdown,
            attrLen: attributed.length,
            path: fastPathTaken ? "fast-append" : "full-assign"
        )

        if let storage = textView.textStorage as? NSTextStorage {
            let storageLen = storage.length
            if storageLen > 0 {
                storage.enumerateAttribute(.attachment,
                                           in: NSRange(location: 0, length: storageLen),
                                           options: []) { value, range, _ in
                    if let table = value as? TableAttachment, table.needsLayoutInvalidation {
                        textView.layoutManager.invalidateLayout(forCharacterRange: range, actualCharacterRange: nil)
                        table.needsLayoutInvalidation = false
                    }
                }
            }
        }

        let layoutStart = CFAbsoluteTimeGetCurrent()
        var ensureLayoutMs: Double = 0
        if fastPathTaken {
            textView.setNeedsLayout()
        } else if (cachedContent != nil || cachedAttributedString != nil) && textView.textContainer.size.width > 1 {
            let tEnsure = CFAbsoluteTimeGetCurrent()
            let containerSize = textView.textContainer.size
            let visibleRect: CGRect
            if textView.bounds.width > 1, textView.bounds.height > 1 {
                visibleRect = CGRect(x: 0, y: 0, width: containerSize.width, height: textView.bounds.height + 800)
            } else {
                visibleRect = CGRect(x: 0, y: 0, width: containerSize.width, height: 1200)
            }
            let visibleGlyphRange = textView.layoutManager.glyphRange(forBoundingRect: visibleRect,
                                                                     in: textView.textContainer)
            if visibleGlyphRange.length > 0 {
                textView.layoutManager.ensureLayout(forGlyphRange: visibleGlyphRange)
            } else {
                textView.setNeedsLayout()
            }
            ensureLayoutMs = (CFAbsoluteTimeGetCurrent() - tEnsure) * 1000
        } else {
            textView.setNeedsLayout()
        }
        textView.invalidateIntrinsicContentSize()
        textView.setNeedsDisplay()
        textView.invalidateCellSizeIfNeeded()
        let layoutElapsed = (CFAbsoluteTimeGetCurrent() - layoutStart) * 1000
        if ensureLayoutMs >= 50 || attributed.length >= 10_000 {
        }

        let attachStart = CFAbsoluteTimeGetCurrent()
        let skipAttachUpdate = fastPathTaken && newAttachInTail == 0
        if skipAttachUpdate {
        } else if textView.textContainer.size.width > 1 {
            textView.updateAttachmentViews()
        } else {
            DispatchQueue.main.async { [weak textView] in
                guard let textView, textView.window != nil else { return }
                textView.updateAttachmentViews()
                textView.invalidateIntrinsicContentSize()
                textView.setNeedsDisplay()
                textView.setNeedsLayout()
                textView.invalidateCellSizeIfNeeded()
            }
        }
        _ = (CFAbsoluteTimeGetCurrent() - attachStart) * 1000
        let updateElapsed = (CFAbsoluteTimeGetCurrent() - updateStart) * 1000
        #if DEBUG
        if updateElapsed >= 2, ScrollMetricsRecorder.shared.isEnabled {
            ScrollMetricsRecorder.shared.record(kind: "mdv", a: updateElapsed,
                b: Double(textView.bounds.height), src: "update",
                note: "chars=\(textView.textStorage.length)")
        }
        #endif

        #if DEBUG
        let msgIdShort = messageId?.uuidString.prefix(8) ?? "—"
        if updateElapsed >= 300 {
            Self.watchdogProbe.warning("[WatchdogProbe][upd] slow updateUIView elapsed=\(String(format: "%.1f", updateElapsed))ms attrLen=\(textView.attributedText?.length ?? 0) markdownLen=\(markdown.count) msgId=\(msgIdShort)")
        }
        Self.recordUpdateUIView(elapsedMs: updateElapsed, attrLen: textView.attributedText?.length ?? 0, msgId: messageId)
        #endif

        if textView.textContainer.size.height < CGFloat.greatestFiniteMagnitude {
            textView.textContainer.size.height = CGFloat.greatestFiniteMagnitude
        }
        #if DEBUG
        MarkdownSnapshotCollector.captureIfEnabled(
            textView: textView,
            phase: "afterUpdateUIView",
            messageId: context.coordinator.renderer.messageId?.uuidString,
            isMeasureView: false
        )
        #endif
    }

    /// Key TextKit injects on laid-out storage to remember the pre-fallback font (CJK / emoji
    /// substitution).
    private static let nsOriginalFontKey = NSAttributedString.Key("NSOriginalFont")

    /// True when `newPrefix` (renderer output) and `oldPrefix` (already laid-out storage) are equal once
    /// TextKit's font-substitution bookkeeping is normalized away.
    private static func prefixesEqualIgnoringFontSubstitution(
        _ newPrefix: NSAttributedString,
        _ oldPrefix: NSAttributedString
    ) -> Bool {
        guard newPrefix.length == oldPrefix.length else { return false }
        guard (newPrefix.string as NSString).isEqual(oldPrefix.string) else { return false }
        let fontKey = NSAttributedString.Key.font
        let full = NSRange(location: 0, length: newPrefix.length)
        var equal = true
        newPrefix.enumerateAttributes(in: full, options: []) { aN, range, stop in
            let aO = oldPrefix.attributes(at: range.location, effectiveRange: nil)
            let fontN = aN[fontKey] as? UIFont
            let fontO = aO[fontKey] as? UIFont
            let originalO = aO[nsOriginalFontKey] as? UIFont
            let fontsOK = (fontN == fontO) || (fontN != nil && fontN == originalO)
            if !fontsOK { equal = false; stop.pointee = true; return }
            var nN = aN; nN.removeValue(forKey: fontKey); nN.removeValue(forKey: nsOriginalFontKey)
            var nO = aO; nO.removeValue(forKey: fontKey); nO.removeValue(forKey: nsOriginalFontKey)
            if !(nN as NSDictionary).isEqual(to: nO) {
                equal = false
                stop.pointee = true
            }
        }
        return equal
    }

    /// Recursively collect `.image` inline nodes from a block tree for logging.
    private static func collectImageNodes(from block: BlockNode) -> [String] {
        var results: [String] = []
        func walkInlines(_ inlines: [InlineNode]) {
            for inline in inlines {
                switch inline {
                case .image(let src, _):
                    results.append(src)
                case .emphasis(let ch), .strong(let ch), .strikethrough(let ch), .link(_, let ch):
                    walkInlines(ch)
                default: break
                }
            }
        }
        func walkBlocks(_ blocks: [BlockNode]) {
            for b in blocks {
                switch b {
                case .paragraph(let inlines), .heading(_, let inlines):
                    walkInlines(inlines)
                case .blockquote(let children):
                    walkBlocks(children)
                case .bulletedList(_, let items):
                    for item in items { walkBlocks(item.children) }
                case .numberedList(_, _, let items):
                    for item in items { walkBlocks(item.children) }
                case .taskList(_, let items):
                    for item in items { walkBlocks(item.children) }
                default: break
                }
            }
        }
        walkBlocks([block])
        return results
    }
}
