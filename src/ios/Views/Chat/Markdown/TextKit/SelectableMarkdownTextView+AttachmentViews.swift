//
//  SelectableMarkdownTextView+AttachmentViews.swift
//  Psyche
//

import AVFoundation
import Combine
import CoreText
import Photos
import SwiftUI
import UIKit

extension SelectableMarkdownTextView {
    // MARK: Attachment Views

    /// Remove all attachment subviews and clear tracking state.
    func clearAllAttachmentViews() {
        for view in attachmentViews { view.removeFromSuperview() }
        attachmentViews.removeAll()
        attachmentViewMap.removeAll()
        codeBlockViewCache.removeAll()
        lastUAVStorageLen = -1
        lastUAVWidth = -1
        lastUAVViewCount = -1
        lastRefreshStorageLen = -1
        lastRefreshWidth = -1
    }

    /// [issue #117-4] Exact on-screen origin for an INLINE attachment overlay.
    func inlineAttachmentOrigin(
        for attachment: NSTextAttachment,
        characterRange range: NSRange,
        glyphRange: NSRange,
        layoutManager: NSLayoutManager
    ) -> CGPoint? {
        guard let mathAttach = attachment as? MathAttachment, !mathAttach.isBlock else { return nil }
        guard glyphRange.length > 0 else { return nil }
        let glyphIndex = glyphRange.location
        let lineFragment = layoutManager.lineFragmentRect(forGlyphAt: glyphIndex, effectiveRange: nil)
        guard lineFragment.height > 0 else { return nil }
        let glyphLocation = layoutManager.location(forGlyphAt: glyphIndex)
        let bounds = mathAttach.attachmentBounds(
            for: self.textContainer,
            proposedLineFragment: lineFragment,
            glyphPosition: glyphLocation,
            characterIndex: range.location
        )
        guard bounds.height > 0 else { return nil }
        return CGPoint(
            x: lineFragment.minX + glyphLocation.x + bounds.origin.x + textContainerInset.left,
            y: lineFragment.minY + glyphLocation.y - bounds.height + textContainerInset.top
        )
    }

    func updateAttachmentViews() {
        if let storage = self.textStorage as? NSTextStorage,
           storage.length == lastUAVStorageLen,
           abs(self.textContainer.size.width - lastUAVWidth) < 0.5,
           !attachmentViewMap.isEmpty,
           attachmentViewMap.count == lastUAVViewCount {
            var allMapped = true
            var currentTableGenSum: UInt64 = 0
            storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length), options: []) { v, _, stop in
                guard let att = v as? NSTextAttachment else { return }
                if attachmentViewMap[ObjectIdentifier(att)] == nil {
                    allMapped = false
                    stop.pointee = true
                }
                if let table = v as? TableAttachment {
                    currentTableGenSum &+= table.contentGeneration
                }
            }
            if allMapped && currentTableGenSum == lastUAVTableGenSum {
                AppLogger(category: "AttachHotPath").info("[UAV][SKIP-DEDUPE] storageLen=\(storage.length) tcW=\(String(format: "%.0f", self.textContainer.size.width)) views=\(self.attachmentViewMap.count) tableGen=\(currentTableGenSum) — fingerprint match, nothing to do")
                return
            }
        }
        let imageAttachmentCount: Int = {
            guard let storage = self.textStorage as? NSTextStorage else { return 0 }
            var n = 0
            storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length), options: []) { v, _, _ in
                if v is ImageAttachment { n += 1 }
            }
            return n
        }()
        if imageAttachmentCount > 0 {
            AppLogger(category: "AttachHotPath").info("[UAV] enter imgAttach=\(imageAttachmentCount) prevViews=\(self.attachmentViews.count) tcW=\(String(format: "%.0f", self.textContainer.size.width))")
        }
        let previousViewMap = attachmentViewMap
        var newViews: [UIView] = []
        var newViewMap: [ObjectIdentifier: UIView] = [:]
        var reusedIds: Set<ObjectIdentifier> = []

        guard let textStorage = self.textStorage as? NSTextStorage,
              let layoutManager = self.layoutManager as? PsycheLayoutManager else {
            for view in attachmentViews { view.removeFromSuperview() }
            attachmentViews.removeAll()
            attachmentViewMap.removeAll()
            lastUAVStorageLen = -1
            lastUAVWidth = -1
            lastUAVViewCount = -1
            return
        }

        let fullRange = NSRange(location: 0, length: textStorage.length)
        let containerWidth = self.textContainer.size.width

        let savedContainerHeight = self.textContainer.size.height
        if savedContainerHeight < CGFloat.greatestFiniteMagnitude {
            self.textContainer.size.height = CGFloat.greatestFiniteMagnitude
        }
        layoutManager.invalidateGlyphs(forCharacterRange: fullRange, changeInLength: 0, actualCharacterRange: nil)
        layoutManager.ensureLayout(forCharacterRange: fullRange)

        textStorage.enumerateAttribute(.attachment, in: fullRange, options: []) { value, range, _ in
            guard let attachment = value as? NSTextAttachment else { return }
            let glyphRange = layoutManager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            var boundingRect = layoutManager.boundingRect(forGlyphRange: glyphRange, in: self.textContainer)
            let existingView = previousViewMap[ObjectIdentifier(attachment)]
            if boundingRect.width < 1 || (containerWidth > 0 && boundingRect.width > containerWidth) {
                boundingRect.size.width = containerWidth
            }
            let inlineOrigin = self.inlineAttachmentOrigin(
                for: attachment, characterRange: range,
                glyphRange: glyphRange, layoutManager: layoutManager)

            let attachId = ObjectIdentifier(attachment)
            let view: UIView

            if let existingView = previousViewMap[attachId] {
                var stale = false
                if let imageAttach = attachment as? ImageAttachment {
                    if imageAttach.needsViewRebuild {
                        AppLogger(category: "AttachHotPath").info("[IMG][UAV] STALE-needsRebuild src=\(ImageAttachment.shortSrc(imageAttach.source)) ptr=\(attachId.hashValue & 0xFFFFFF)")
                        stale = true
                        imageAttach.needsViewRebuild = false
                    }
                    if imageAttach.loadedImage == nil {
                        imageAttach.onLoad = { [weak self] in
                            DispatchQueue.main.async { self?.refreshAttachmentViews() }
                        }
                        imageAttach.beginLoadingIfNeeded()
                    } else if !stale {
                        AppLogger(category: "AttachHotPath")
                            .info("[IMG][REUSE-LOADED] src=\(ImageAttachment.shortSrc(imageAttach.source)) ptr=\(attachId.hashValue & 0xFFFFFF) — image present, view NOT rebuilt")
                        imageAttach.onLoad = nil
                    } else {
                        imageAttach.onLoad = nil
                    }
                    if !stale && imageAttach.loadedImage != nil {
                        let hasImageView = existingView.subviews.contains(where: { $0 is UIImageView || ($0.subviews.contains(where: { $0 is UIImageView })) })
                        if !hasImageView {
                            AppLogger(category: "AttachHotPath").info("[IMG][UAV] STALE-placeholderToLoaded src=\(ImageAttachment.shortSrc(imageAttach.source)) ptr=\(attachId.hashValue & 0xFFFFFF) — replacing placeholder with image view")
                            stale = true
                        }
                    }
                } else if let videoAttach = attachment as? VideoAttachment {
                    videoAttach.onLoad = { [weak self] in
                        DispatchQueue.main.async { self?.refreshAttachmentViews() }
                    }
                    videoAttach.beginLoadingIfNeeded()
                    if videoAttach.thumbnail != nil {
                        stale = !existingView.subviews.contains(where: { $0 is UIImageView || ($0.subviews.contains(where: { $0 is UIImageView })) })
                    }
                } else if let mathAttach = attachment as? MathAttachment {
                    if mathAttach.needsViewRebuild {
                        stale = true
                        mathAttach.needsViewRebuild = false
                    }
                    mathAttach.onLoad = { [weak self] in
                        self?.scheduleCoalescedMathRefresh()
                    }
                    mathAttach.beginRenderingIfNeeded()
                    if !stale, mathAttach.renderedImage != nil {
                        stale = !existingView.subviews.contains(where: { $0 is UIImageView || ($0.subviews.contains(where: { $0 is UIImageView })) })
                    }
                } else if let codeBlock = attachment as? CodeBlockAttachment {
                    codeBlockViewCache[codeBlock.blockIndex] = existingView
                } else if let tableAttach = attachment as? TableAttachment {
                    let liveScroll = TableAttachment.tableScrollView(in: existingView)
                    let sizeMismatch = abs(existingView.frame.size.height - boundingRect.height) > 1
                        || abs(existingView.frame.size.width - boundingRect.width) > 1
                    if let liveScroll,
                       liveScroll.isTracking || liveScroll.isDragging || liveScroll.isDecelerating {
                        if tableAttach.needsViewRebuild || sizeMismatch {
                            liveScroll.onInteractionEnded = { [weak self] in
                                DispatchQueue.main.async { self?.refreshAttachmentViews() }
                            }
                        }
                    } else if tableAttach.needsViewRebuild {
                        stale = true
                        tableAttach.needsViewRebuild = false
                    } else if sizeMismatch {
                        stale = true
                    }
                }

                if stale {
                    existingView.removeFromSuperview()
                    if let imageAttach = attachment as? ImageAttachment {
                        AppLogger(category: "AttachHotPath").info("[IMG][UAV] RECREATE src=\(ImageAttachment.shortSrc(imageAttach.source)) ptr=\(attachId.hashValue & 0xFFFFFF) — same attachment, but stale view → makeView")
                        view = imageAttach.makeView(width: boundingRect.width)
                    } else if let videoAttach = attachment as? VideoAttachment {
                        view = videoAttach.makeView(width: boundingRect.width)
                    } else if let mathAttach = attachment as? MathAttachment {
                        view = mathAttach.makeView(width: boundingRect.width)
                    } else if let tableAttach = attachment as? TableAttachment {
                        if let oldScroll = TableAttachment.tableScrollView(in: existingView),
                           oldScroll.contentOffset.x > 0 {
                            tableAttach.preservedScrollOffset = oldScroll.contentOffset
                        }
                        tableAttach.onOpenURL = { [weak self] url in
                            if let coordinator = self?.delegate as? SelectableMarkdownView.Coordinator,
                               let openURL = coordinator.openURL {
                                openURL(url)
                            } else {
                                UIApplication.shared.open(url)
                            }
                        }
                        view = tableAttach.makeView(width: boundingRect.width)
                    } else {
                        view = existingView
                    }
                } else {
                    if let imageAttach = attachment as? ImageAttachment {
                        AppLogger(category: "AttachHotPath").info("[IMG][UAV] REUSE src=\(ImageAttachment.shortSrc(imageAttach.source)) ptr=\(attachId.hashValue & 0xFFFFFF) — view kept, only frame updated")
                    }
                    view = existingView
                }
                reusedIds.insert(attachId)
                view.frame = CGRect(origin: inlineOrigin ?? boundingRect.origin, size: view.frame.size)
            } else if let codeBlock = attachment as? CodeBlockAttachment {
                if let previousView = codeBlockViewCache[codeBlock.blockIndex] {
                    codeBlock.updateExistingView(previousView)
                    view = previousView
                    view.frame = CGRect(
                        origin: boundingRect.origin,
                        size: CGSize(width: boundingRect.width, height: view.frame.size.height)
                    )
                } else {
                    view = codeBlock.makeView(width: boundingRect.width)
                }
                codeBlockViewCache[codeBlock.blockIndex] = view
            } else if let table = attachment as? TableAttachment {
                table.onOpenURL = { [weak self] url in
                    if let coordinator = self?.delegate as? SelectableMarkdownView.Coordinator,
                       let openURL = coordinator.openURL {
                        openURL(url)
                    } else {
                        UIApplication.shared.open(url)
                    }
                }
                view = table.makeView(width: boundingRect.width)
            } else if let thematicBreak = attachment as? ThematicBreakAttachment {
                view = thematicBreak.makeView(width: boundingRect.width)
            } else if let imageAttach = attachment as? ImageAttachment {
                AppLogger(category: "AttachHotPath").info("[IMG][UAV] NEW src=\(ImageAttachment.shortSrc(imageAttach.source)) ptr=\(attachId.hashValue & 0xFFFFFF) — no previous view (first render OR ObjectIdentifier changed) → makeView")
                if imageAttach.loadedImage == nil {
                    imageAttach.onLoad = { [weak self] in
                        DispatchQueue.main.async { self?.refreshAttachmentViews() }
                    }
                    imageAttach.beginLoadingIfNeeded()
                } else {
                    imageAttach.onLoad = nil
                }
                view = imageAttach.makeView(width: boundingRect.width)
            } else if let videoAttach = attachment as? VideoAttachment {
                videoAttach.onLoad = { [weak self] in
                    DispatchQueue.main.async { self?.refreshAttachmentViews() }
                }
                videoAttach.beginLoadingIfNeeded()
                view = videoAttach.makeView(width: boundingRect.width)
            } else if let audioAttach = attachment as? AudioAttachment {
                view = audioAttach.makeView(width: boundingRect.width)
            } else if let mathAttach = attachment as? MathAttachment {
                mathAttach.onLoad = { [weak self] in
                    self?.scheduleCoalescedMathRefresh()
                }
                mathAttach.beginRenderingIfNeeded()
                view = mathAttach.makeView(width: boundingRect.width)
            } else {
                return
            }

            var resolvedInlineOrigin = inlineOrigin
            if boundingRect.origin == .zero {
                layoutManager.invalidateGlyphs(forCharacterRange: range, changeInLength: 0, actualCharacterRange: nil)
                layoutManager.ensureLayout(forCharacterRange: NSRange(location: 0, length: textStorage.length))
                let retryGlyphRange = layoutManager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
                let retry = layoutManager.boundingRect(forGlyphRange: retryGlyphRange, in: self.textContainer)
                if retry.origin != .zero {
                    boundingRect = retry
                    resolvedInlineOrigin = self.inlineAttachmentOrigin(
                        for: attachment, characterRange: range,
                        glyphRange: retryGlyphRange, layoutManager: layoutManager)
                }
            }
            view.frame.origin = resolvedInlineOrigin ?? boundingRect.origin
            if view.superview !== self {
                self.addSubview(view)
            }
            newViews.append(view)
            newViewMap[attachId] = view
        }

        let newViewSet = Set(newViewMap.values.map { ObjectIdentifier($0) })
        for (id, view) in previousViewMap where !reusedIds.contains(id) && newViewMap[id] == nil {
            if newViewSet.contains(ObjectIdentifier(view)) { continue }
            view.removeFromSuperview()
        }

        if self.textContainer.size.height != savedContainerHeight {
            self.textContainer.size.height = savedContainerHeight
        }

        attachmentViews = newViews
        attachmentViewMap = newViewMap
        if let storage = self.textStorage as? NSTextStorage {
            lastUAVStorageLen = storage.length
            var sum: UInt64 = 0
            storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length), options: []) { v, _, _ in
                if let table = v as? TableAttachment { sum &+= table.contentGeneration }
            }
            lastUAVTableGenSum = sum
        }
        lastUAVWidth = self.textContainer.size.width
        lastUAVViewCount = newViewMap.count
        setNeedsDisplay()
        #if DEBUG
        MessageListSnapshotCollector.captureIfEnabled(
            from: self,
            trigger: "mtv.updateAttachmentViews",
            triggerDetail: String(format: "%p", Int(bitPattern: Unmanaged.passUnretained(self).toOpaque()))
        )
        #endif
    }

    /// Re-layout attachment views after an async image/video load completes.
    func refreshAttachmentViews() {
        guard !isCoalescingRefresh else {
            coalescedRefreshPending = true
            return
        }
        isCoalescingRefresh = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.isCoalescingRefresh = false
            let hadBurst = self.coalescedRefreshPending
            self.coalescedRefreshPending = false
            if hadBurst {
                AppLogger(category: "AttachHotPath").info("[REFRESH] burst coalesced — collapsed into a single updateAttachmentViews + invalidateCellSize")
            }
            self.performRefreshAttachmentViews()
        }
    }

    private func performRefreshAttachmentViews() {
        AppLogger(category: "AttachHotPath").info("[REFRESH] entry — async media-load callback fired (image/video/math finished loading); will run updateAttachmentViews + invalidateCellSize")
        guard window != nil else {
            pendingRefreshAfterWindowAttach = true
            return
        }
        if isRefreshingAttachments {
            reentryGuardHits &+= 1
            attachLogger.warning("[AttachHang][Refresh] RE-ENTRY BLOCKED hits=\(self.reentryGuardHits) window=\(self.window != nil) attachmentViews=\(self.attachmentViews.count)")
            return
        }
        isRefreshingAttachments = true
        defer { isRefreshingAttachments = false }
        if let layoutManager = self.layoutManager as? PsycheLayoutManager,
           let textStorage = self.textStorage as? NSTextStorage {
            let full = NSRange(location: 0, length: textStorage.length)
            layoutManager.invalidateLayout(forCharacterRange: full, actualCharacterRange: nil)
            if let container = self.textContainer as NSTextContainer? {
                layoutManager.ensureLayout(for: container)
            }
        }
        lastSizedStorageLen = -1
        lastSizedWidth = -1
        lastComputedHeight = 0

        let storageLen = (self.textStorage as? NSTextStorage)?.length ?? -1
        let widthNow = self.textContainer.size.width
        let sameContent = storageLen >= 0
            && storageLen == lastRefreshStorageLen
            && abs(widthNow - lastRefreshWidth) < 0.5
            && !attachmentViewMap.isEmpty
        lastRefreshStorageLen = storageLen
        lastRefreshWidth = widthNow

        if sameContent {
            AppLogger(category: "AttachHotPath").info("[REFRESH] in-place — same content (len=\(storageLen) w=\(String(format: "%.0f", widthNow))), repositioning \(self.attachmentViewMap.count) attachment view(s) without teardown")
        } else {
            for view in attachmentViews { view.removeFromSuperview() }
            attachmentViews.removeAll()
            attachmentViewMap.removeAll()
            codeBlockViewCache.removeAll()
        }
        lastUAVStorageLen = -1
        lastUAVWidth = -1
        lastUAVViewCount = -1
        updateAttachmentViews()
        if let cell = enclosingSelfSizingCell(),
           let cv = cell.superview as? UICollectionView,
           let layout = cv.collectionViewLayout as? MessageListLayout,
           let key = cell.contentKey {
            layout.invalidateMemo(forKey: SelfSizingCell.renderQualifiedKey(key, for: cell))
            layout.invalidateMemo(forKey: key)
        }
        if let coord = self.delegate as? SelectableMarkdownView.Coordinator {
            coord.cachedSizes.removeAll(keepingCapacity: true)
            coord.cachedSizeMarkdownCount = -1
        }
        invalidateCellSizeIfNeeded()
    }

    /// Walk up to the owning `SelfSizingCell`, if this text view is hosted in one.
    private func enclosingSelfSizingCell() -> SelfSizingCell? {
        var v: UIView? = self
        while let cur = v {
            if let cell = cur as? SelfSizingCell { return cell }
            v = cur.superview
        }
        return nil
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        #if DEBUG
        if ScrollMetricsRecorder.shared.isEnabled {
            ScrollMetricsRecorder.shared.record(kind: "tvwin", a: window == nil ? 0 : 1,
                key: SelectableMarkdownView.diagId(self))
        }
        #endif
        if window == nil {
            layer.contents = nil
            for sub in attachmentViews {
                sub.layer.contents = nil
            }
        } else {
            if pendingRefreshAfterWindowAttach {
                pendingRefreshAfterWindowAttach = false
                DispatchQueue.main.async { [weak self] in
                    self?.refreshAttachmentViews()
                }
            }
            if deferredCorrectionPending {
                DispatchQueue.main.async { [weak self] in
                    self?.consumeDeferredCorrectionIfNeeded()
                }
            }
        }
    }
}
