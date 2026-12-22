//
//  MarkdownNSRenderer.swift
//  Psyche
//

import AVFoundation
import Combine
import CoreText
import Photos
import SwiftUI
import UIKit

// MARK: - MarkdownNSRenderer

/// Converts `[BlockNode]` → `NSMutableAttributedString` for display in a UITextView.
final class MarkdownNSRenderer {
    private(set) var theme: SelectableMarkdownTheme

    /// Assistant message this renderer belongs to.
    var messageId: UUID?
    /// Block identity for table slot-cache disambiguation.
    var blockId: UUID?

    init(baseFontSize: CGFloat? = nil) {
        self.theme = SelectableMarkdownTheme(baseFontSize: baseFontSize)
    }

    func updateFontSize(_ size: CGFloat) {
        theme = SelectableMarkdownTheme(baseFontSize: size)
    }
    private var bodyLineSpacing: CGFloat { PsycheProseMetrics.bodyLineSpacing(for: theme.baseFont) }
    private var quoteLineSpacing: CGFloat {
        max(0, PsycheProseMetrics.quoteLineHeight * theme.baseFontSize / PsycheProseMetrics.baseBodySize - theme.baseFont.lineHeight)
    }
    private let listItemTopMargin = PsycheMetrics.Conversation.listItemSpacing

    /// Reuse existing media attachments across re-renders to avoid reload flicker during streaming.
    var imageAttachmentCache: [String: ImageAttachment] = [:]
    var videoAttachmentCache: [String: VideoAttachment] = [:]
    var audioAttachmentCache: [String: AudioAttachment] = [:]
    /// Reuse code block attachments by index to preserve ObjectIdentifier across streaming re-renders.
    var codeBlockAttachmentCache: [Int: CodeBlockAttachment] = [:]
    /// Content hashes for code blocks, keyed by sequential index.
    var codeBlockContentHashes: [Int: Int] = [:]
    /// Reuse table attachments by content hash so the same table layout can be reused even when re-rendered
    /// in a different message slot or after the renderer was wiped for an unrelated reason.
    var tableAttachmentCache: [Int: TableAttachment] = [:]
    /// LRU eviction order for `tableAttachmentCache` so the cache cannot grow without bound when the user
    /// scrolls through long history.
    var tableAttachmentLRU: [Int] = []
    private let tableAttachmentCacheCap = 64
    /// HangFix(2026-05-14) - per-slot identity preservation for in-progress streaming tables.
    var tableSlotCache: [String: TableAttachment] = [:]
    /// Map TableAttachment instance → its current contentHash key in `tableAttachmentCache` so the
    /// implementation can re-key when `update()` mutates an in-place attachment.
    var tableAttachmentReverseKey: [ObjectIdentifier: Int] = [:]
    var mathAttachmentCache: [String: MathAttachment] = [:]
    private var codeBlockIndex = 0
    private var tableIndex = 0

    private struct RenderedBlock {
        let attributed: NSAttributedString
        let topMargin: CGFloat?
        let bottomMargin: CGFloat?
        let isBlockAttachment: Bool
        let isDivider: Bool

        init(attributed: NSAttributedString, topMargin: CGFloat?, bottomMargin: CGFloat?,
             isBlockAttachment: Bool = false, isDivider: Bool = false) {
            self.attributed = attributed
            self.topMargin = topMargin
            self.bottomMargin = bottomMargin
            self.isBlockAttachment = isBlockAttachment
            self.isDivider = isDivider
        }
    }

    func render(blocks: [BlockNode]) -> NSAttributedString {
        codeBlockIndex = 0
        tableIndex = 0
        let t0 = CFAbsoluteTimeGetCurrent()
        let tableCountBefore = tableAttachmentCache.count

        let result = renderBlockSequence(blocks, listDepth: 0, quoteDepth: 0, tightSpacing: false).attributed
        let elapsed = (CFAbsoluteTimeGetCurrent() - t0) * 1000

        if elapsed >= 20 || tableIndex > 0 {
            let level = elapsed >= 100 ? "🔥" : ""
            let mid = messageId?.uuidString.prefix(8) ?? "?"
            let rId = String(ObjectIdentifier(self).hashValue & 0xFFFFFF, radix: 16)
            Self.rendererLogger.info("[RND]\(level) mid=\(mid) rnd=\(rId) blocks=\(blocks.count) tables=\(tableIndex) codeBlocks=\(codeBlockIndex) attrLen=\(result.length) \(String(format: "%.1f", elapsed))ms tableCache=\(tableCountBefore)→\(tableAttachmentCache.count)")
        }
        return result
    }

    fileprivate static let rendererLogger = AppLogger(category: "MarkdownRenderer")

    // MARK: Block Rendering

    private func renderBlock(_ block: BlockNode, listDepth: Int, quoteDepth: Int) -> RenderedBlock {
        switch block {
        case .paragraph(let content):
            return renderParagraph(content, listDepth: listDepth, quoteDepth: quoteDepth)
        case .heading(let level, let content):
            return renderHeading(level: level, content: content, quoteDepth: quoteDepth)
        case .codeBlock(let fenceInfo, let content):
            return renderCodeBlockAttachment(fenceInfo: fenceInfo, content: content, quoteDepth: quoteDepth)
        case .blockquote(let children):
            return renderBlockquote(children: children, listDepth: listDepth, quoteDepth: quoteDepth)
        case .bulletedList(let isTight, let items):
            return renderBulletedList(isTight: isTight, items: items, listDepth: listDepth, quoteDepth: quoteDepth)
        case .numberedList(let isTight, let start, let items):
            return renderNumberedList(isTight: isTight, start: start, items: items, listDepth: listDepth, quoteDepth: quoteDepth)
        case .taskList(let isTight, let items):
            return renderTaskList(isTight: isTight, items: items, listDepth: listDepth, quoteDepth: quoteDepth)
        case .table(let alignments, let rows):
            return renderTableAttachment(alignments: alignments, rows: rows)
        case .thematicBreak:
            return renderThematicBreakAttachment()
        case .htmlBlock(let content):
            return renderHTMLBlock(content, quoteDepth: quoteDepth)
        case .mathBlock(let content):
            return renderMathBlockAttachment(latex: content)
        }
    }

    private func renderBlockSequence(_ blocks: [BlockNode], listDepth: Int, quoteDepth: Int, tightSpacing: Bool) -> RenderedBlock {
        mergeRenderedBlocks(
            blocks.map { renderBlock($0, listDepth: listDepth, quoteDepth: quoteDepth) },
            tightSpacing: tightSpacing
        )
    }

    private func mergeRenderedBlocks(_ blocks: [RenderedBlock], tightSpacing: Bool) -> RenderedBlock {
        guard let first = blocks.first else {
            return RenderedBlock(attributed: NSAttributedString(), topMargin: nil, bottomMargin: nil)
        }

        let result = NSMutableAttributedString(attributedString: first.attributed)
        for i in 1..<blocks.count {
            let previous = blocks[i - 1]
            let current = blocks[i]
            let suppressBottom = tightSpacing && !previous.isBlockAttachment && !current.isBlockAttachment
            let previousBottom = suppressBottom ? 0 : (previous.bottomMargin ?? 0)
            let spacing = previous.isDivider || current.isDivider
                ? PsycheSpacing.sm
                : max(current.topMargin ?? 0, previousBottom)
            addSpacingAfterBlock(result, spacing: spacing)
            result.append(blockSeparator(height: spacing))
            result.append(current.attributed)
        }

        return RenderedBlock(
            attributed: result,
            topMargin: first.topMargin,
            bottomMargin: blocks.last?.bottomMargin
        )
    }

    private func blockSeparator(height: CGFloat) -> NSAttributedString {
        let separator = NSMutableAttributedString(string: "\n")
        let style = NSMutableParagraphStyle()
        style.minimumLineHeight = 0
        style.maximumLineHeight = 0.01
        style.lineSpacing = 0
        separator.addAttributes([
            .font: UIFont.systemFont(ofSize: 0.01),
            .paragraphStyle: style,
        ], range: NSRange(location: 0, length: 1))
        return separator
    }

    /// Sets `paragraphSpacing` on the last paragraph of the attributed string so TextKit adds space after
    /// it.
    private func addSpacingAfterBlock(_ attrStr: NSMutableAttributedString, spacing: CGFloat) {
        guard attrStr.length > 0 else { return }
        let text = attrStr.string as NSString
        let lastParaRange = text.paragraphRange(for: NSRange(location: max(text.length - 1, 0), length: 0))
        let style: NSMutableParagraphStyle
        if let existing = attrStr.attribute(.paragraphStyle, at: lastParaRange.location, effectiveRange: nil) as? NSParagraphStyle {
            style = existing.mutableCopy() as! NSMutableParagraphStyle
        } else {
            style = NSMutableParagraphStyle()
        }
        style.paragraphSpacing = spacing
        attrStr.addAttribute(.paragraphStyle, value: style, range: lastParaRange)
    }

    // MARK: Paragraph

    private func renderParagraph(_ inlines: [InlineNode], listDepth: Int, quoteDepth: Int) -> RenderedBlock {
        let baseAttrs = baseAttributes(quoteDepth: quoteDepth)
        return RenderedBlock(
            attributed: renderInlines(inlines, baseAttributes: baseAttrs),
            topMargin: 0,
            bottomMargin: listDepth > 0 ? PsycheSpacing.md : PsycheMetrics.Conversation.paragraphSpacing
        )
    }

    // MARK: Heading

    private func renderHeading(level: Int, content: [InlineNode], quoteDepth: Int) -> RenderedBlock {
        var attrs = baseAttributes(quoteDepth: quoteDepth)
        let font = theme.headingFont(level: level)
        attrs[.font] = font
        let style = NSMutableParagraphStyle()
        let scale = theme.baseFontSize / PsycheProseMetrics.baseBodySize
        let target = level == 3 ? PsycheProseMetrics.h3LineHeight : PsycheProseMetrics.bodyLineHeight
        style.lineSpacing = max(0, target * scale - font.lineHeight)
        if quoteDepth > 0 {
            style.headIndent = CGFloat(quoteDepth) * Self.quoteIndentPerLevel
            style.firstLineHeadIndent = style.headIndent
        }
        attrs[.paragraphStyle] = style
        return RenderedBlock(
            attributed: renderInlines(content, baseAttributes: attrs),
            topMargin: PsycheMetrics.Conversation.paragraphSpacing,
            bottomMargin: PsycheSpacing.sm
        )
    }

    // MARK: Code Block (NSTextAttachment)

    private func renderCodeBlockAttachment(fenceInfo: String?, content: String, quoteDepth: Int = 0) -> RenderedBlock {
        let parsedLang = fenceInfo?.split(separator: " ").first.map(String.init)
        let language = (parsedLang?.isEmpty == false) ? parsedLang : "text"
        let trimmed = content.hasSuffix("\n") ? String(content.dropLast()) : content
        let idx = codeBlockIndex
        codeBlockIndex += 1

        var hasher = Hasher()
        hasher.combine(trimmed)
        hasher.combine(language)
        let contentHash = hasher.finalize()

        let attachment: CodeBlockAttachment
        if let cached = codeBlockAttachmentCache[idx], codeBlockContentHashes[idx] == contentHash {
            cached.blockIndex = idx
            attachment = cached
        } else {
            attachment = CodeBlockAttachment(code: trimmed, language: language, theme: theme, quoteDepth: quoteDepth, contentFingerprint: contentHash)
            attachment.blockIndex = idx
            codeBlockAttachmentCache[idx] = attachment
            codeBlockContentHashes[idx] = contentHash
        }

        let result = NSMutableAttributedString(attachment: attachment)
        result.addAttribute(.font, value: theme.baseFont, range: NSRange(location: 0, length: result.length))
        return RenderedBlock(
            attributed: result,
            topMargin: 6,
            bottomMargin: 4,
            isBlockAttachment: true
        )
    }

    // MARK: Blockquote

    private func renderBlockquote(children: [BlockNode], listDepth: Int, quoteDepth: Int) -> RenderedBlock {
        let newDepth = quoteDepth + 1
        let renderedChildren = renderBlockSequence(children, listDepth: listDepth, quoteDepth: newDepth, tightSpacing: false)
        let result = NSMutableAttributedString(attributedString: renderedChildren.attributed)
        let fullRange = NSRange(location: 0, length: result.length)
        if fullRange.length > 0 {
            var deeperRanges: [NSRange] = []
            result.enumerateAttribute(.blockquoteDepth, in: fullRange, options: []) { value, range, _ in
                let existing = (value as? Int) ?? 0
                if existing < newDepth { deeperRanges.append(range) }
            }
            for range in deeperRanges {
                result.addAttribute(.blockquoteDepth, value: newDepth, range: range)
            }
            result.addAttribute(.foregroundColor, value: theme.secondaryLabelColor, range: fullRange)
        }
        return RenderedBlock(
            attributed: result,
            topMargin: PsycheMetrics.Conversation.paragraphSpacing,
            bottomMargin: renderedChildren.bottomMargin
        )
    }

    // MARK: Bulleted List

    private func renderBulletedList(isTight: Bool, items: [RawListItem], listDepth: Int, quoteDepth: Int) -> RenderedBlock {
        var renderedItems: [RenderedBlock] = []
        let itemStartIndent = CGFloat(quoteDepth) * Self.quoteIndentPerLevel + CGFloat(listDepth) * Self.listIndentPerLevel
        let itemContentIndent = itemStartIndent + Self.listIndentPerLevel

        let bulletGlyph: String
        switch listDepth {
        case 0: bulletGlyph = "\u{2022}"
        case 1: bulletGlyph = "\u{25E6}"
        default: bulletGlyph = "\u{25AA}"
        }
        let bulletColor = quoteDepth > 0 ? theme.secondaryLabelColor : theme.labelColor
        var bulletAttrs = baseAttributes(quoteDepth: quoteDepth)
        bulletAttrs[.foregroundColor] = bulletColor
        bulletAttrs[.font] = UIFont.systemFont(ofSize: theme.baseFontSize * 1.25, weight: .bold)
        bulletAttrs[.baselineOffset] = -theme.baseFontSize * 0.05

        for item in items {
            let itemResult = NSMutableAttributedString()
            itemResult.append(NSAttributedString(string: bulletGlyph, attributes: bulletAttrs))
            itemResult.append(NSAttributedString(string: "  ", attributes: baseAttributes(quoteDepth: quoteDepth)))
            let child = renderListItemChildren(item.children, listDepth: listDepth + 1, quoteDepth: quoteDepth, isTight: isTight)
            itemResult.append(child.attributed)
            applyListIndent(
                to: itemResult,
                firstLineIndent: itemStartIndent,
                continuationIndent: itemContentIndent
            )
            renderedItems.append(
                RenderedBlock(
                    attributed: itemResult,
                    topMargin: listItemTopMargin,
                    bottomMargin: child.bottomMargin
                )
            )
        }
        let merged = mergeRenderedBlocks(renderedItems, tightSpacing: isTight)
        return RenderedBlock(
            attributed: merged.attributed,
            topMargin: merged.topMargin,
            bottomMargin: max(merged.bottomMargin ?? 0, 16)
        )
    }

    // MARK: Numbered List

    private func renderNumberedList(isTight: Bool, start: Int, items: [RawListItem], listDepth: Int, quoteDepth: Int) -> RenderedBlock {
        var renderedItems: [RenderedBlock] = []
        let itemStartIndent = CGFloat(quoteDepth) * Self.quoteIndentPerLevel + CGFloat(listDepth) * Self.listIndentPerLevel
        let itemContentIndent = itemStartIndent + Self.listIndentPerLevel

        for (i, item) in items.enumerated() {
            let number = "\(start + i). "
            let itemResult = NSMutableAttributedString(string: number, attributes: baseAttributes(quoteDepth: quoteDepth))
            let child = renderListItemChildren(item.children, listDepth: listDepth + 1, quoteDepth: quoteDepth, isTight: isTight)
            itemResult.append(child.attributed)
            applyListIndent(
                to: itemResult,
                firstLineIndent: itemStartIndent,
                continuationIndent: itemContentIndent
            )
            renderedItems.append(
                RenderedBlock(
                    attributed: itemResult,
                    topMargin: listItemTopMargin,
                    bottomMargin: child.bottomMargin
                )
            )
        }
        let merged = mergeRenderedBlocks(renderedItems, tightSpacing: isTight)
        return RenderedBlock(
            attributed: merged.attributed,
            topMargin: merged.topMargin,
            bottomMargin: max(merged.bottomMargin ?? 0, 16)
        )
    }

    // MARK: Task List

    private func renderTaskList(isTight: Bool, items: [RawTaskListItem], listDepth: Int, quoteDepth: Int) -> RenderedBlock {
        var renderedItems: [RenderedBlock] = []
        let itemStartIndent = CGFloat(quoteDepth) * Self.quoteIndentPerLevel + CGFloat(listDepth) * Self.listIndentPerLevel
        let itemContentIndent = itemStartIndent + Self.listIndentPerLevel

        for item in items {
            let checkbox = item.isCompleted ? "☑ " : "☐ "
            let itemResult = NSMutableAttributedString(string: checkbox, attributes: baseAttributes(quoteDepth: quoteDepth))
            let child = renderListItemChildren(item.children, listDepth: listDepth + 1, quoteDepth: quoteDepth, isTight: isTight)
            itemResult.append(child.attributed)
            applyListIndent(
                to: itemResult,
                firstLineIndent: itemStartIndent,
                continuationIndent: itemContentIndent
            )
            renderedItems.append(
                RenderedBlock(
                    attributed: itemResult,
                    topMargin: listItemTopMargin,
                    bottomMargin: child.bottomMargin
                )
            )
        }
        let merged = mergeRenderedBlocks(renderedItems, tightSpacing: isTight)
        return RenderedBlock(
            attributed: merged.attributed,
            topMargin: merged.topMargin,
            bottomMargin: max(merged.bottomMargin ?? 0, 16)
        )
    }

    private func renderListItemChildren(_ children: [BlockNode], listDepth: Int, quoteDepth: Int, isTight: Bool) -> RenderedBlock {
        renderBlockSequence(children, listDepth: listDepth, quoteDepth: quoteDepth, tightSpacing: isTight)
    }

    private func applyListIndent(to attributed: NSMutableAttributedString, firstLineIndent: CGFloat, continuationIndent: CGFloat) {
        guard attributed.length > 0 else { return }

        let text = attributed.string as NSString
        let total = NSRange(location: 0, length: text.length)
        var cursor = total.location
        var isFirstParagraph = true

        while cursor < NSMaxRange(total) {
            let paragraphRange = text.paragraphRange(for: NSRange(location: cursor, length: 0))
            let effectiveRange = NSIntersectionRange(paragraphRange, total)
            guard effectiveRange.length > 0 else { break }

            let style: NSMutableParagraphStyle
            if let existing = attributed.attribute(.paragraphStyle, at: effectiveRange.location, effectiveRange: nil) as? NSParagraphStyle {
                style = existing.mutableCopy() as! NSMutableParagraphStyle
            } else {
                style = NSMutableParagraphStyle()
                style.lineSpacing = bodyLineSpacing
            }
            style.headIndent = max(style.headIndent, continuationIndent)
            if isFirstParagraph {
                style.firstLineHeadIndent = max(style.firstLineHeadIndent, firstLineIndent)
                isFirstParagraph = false
            } else {
                style.firstLineHeadIndent = max(style.firstLineHeadIndent, continuationIndent)
            }
            attributed.addAttribute(.paragraphStyle, value: style, range: effectiveRange)

            cursor = NSMaxRange(paragraphRange)
        }
    }

    // MARK: Table (NSTextAttachment)

    private func renderTableAttachment(alignments: [RawTableColumnAlignment], rows: [RawTableRow]) -> RenderedBlock {
        let idx = tableIndex
        tableIndex += 1

        var hasher = Hasher()
        hasher.combine(alignments)
        hasher.combine(rows)
        let contentHash = hasher.finalize()

        let slotKey = "\(messageId?.uuidString ?? "nil"):\(blockId?.uuidString ?? "_"):\(idx)"

        let attachment: TableAttachment
        if let cached = tableAttachmentCache[contentHash] {
            attachment = cached
            if let pos = tableAttachmentLRU.firstIndex(of: contentHash) {
                tableAttachmentLRU.remove(at: pos)
            }
            tableAttachmentLRU.append(contentHash)
            tableSlotCache[slotKey] = cached
            tableAttachmentReverseKey[ObjectIdentifier(cached)] = contentHash
            Self.rendererLogger.info("[RND] table#\(idx) CACHE HIT rows=\(rows.count) cols=\(alignments.count) hash=\(contentHash)")
        } else if let slotAttachment = tableSlotCache[slotKey] {
            slotAttachment.update(alignments: alignments, rows: rows)
            attachment = slotAttachment
            if let oldHash = tableAttachmentReverseKey[ObjectIdentifier(slotAttachment)] {
                if let pos = tableAttachmentLRU.firstIndex(of: oldHash) {
                    tableAttachmentLRU.remove(at: pos)
                }
                tableAttachmentCache.removeValue(forKey: oldHash)
            }
            tableAttachmentCache[contentHash] = slotAttachment
            tableAttachmentLRU.append(contentHash)
            tableAttachmentReverseKey[ObjectIdentifier(slotAttachment)] = contentHash
            Self.rendererLogger.info("[RND] table#\(idx) CACHE UPDATE rows=\(rows.count) cols=\(alignments.count) newHash=\(contentHash)")
        } else {
            attachment = TableAttachment(alignments: alignments, rows: rows, theme: theme)
            tableAttachmentCache[contentHash] = attachment
            tableAttachmentLRU.append(contentHash)
            tableSlotCache[slotKey] = attachment
            tableAttachmentReverseKey[ObjectIdentifier(attachment)] = contentHash
            while tableAttachmentLRU.count > tableAttachmentCacheCap {
                let evict = tableAttachmentLRU.removeFirst()
                if let dropped = tableAttachmentCache.removeValue(forKey: evict) {
                    tableAttachmentReverseKey.removeValue(forKey: ObjectIdentifier(dropped))
                    for (slot, att) in tableSlotCache where att === dropped {
                        tableSlotCache.removeValue(forKey: slot)
                    }
                }
            }
            Self.rendererLogger.info("[RND] table#\(idx) CACHE MISS rows=\(rows.count) cols=\(alignments.count) newHash=\(contentHash) cacheSize=\(tableAttachmentCache.count)")
        }

        let result = NSMutableAttributedString()
        let separatorPara = NSMutableParagraphStyle()
        separatorPara.paragraphSpacing = 0
        separatorPara.paragraphSpacingBefore = 0
        separatorPara.lineSpacing = 0
        let sepAttrs: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: 0.01),
            .paragraphStyle: separatorPara,
        ]
        result.append(NSAttributedString(string: "\u{2028}", attributes: sepAttrs))
        let attachPart = NSMutableAttributedString(attachment: attachment)
        attachPart.addAttribute(.font, value: theme.baseFont, range: NSRange(location: 0, length: attachPart.length))
        result.append(attachPart)
        result.append(NSAttributedString(string: "\u{2028}", attributes: sepAttrs))
        return RenderedBlock(
            attributed: result,
            topMargin: theme.baseFontSize * 0.6,
            bottomMargin: theme.baseFontSize * 0.6,
            isBlockAttachment: true
        )
    }

    // MARK: Thematic Break (NSTextAttachment)

    private func renderThematicBreakAttachment() -> RenderedBlock {
        let attachment = ThematicBreakAttachment(theme: theme)
        let result = NSMutableAttributedString(attachment: attachment)
        result.addAttribute(.font, value: theme.baseFont, range: NSRange(location: 0, length: result.length))
        return RenderedBlock(attributed: result, topMargin: PsycheSpacing.sm, bottomMargin: PsycheSpacing.sm,
                             isBlockAttachment: true, isDivider: true)
    }

    // MARK: HTML Block

    private func renderHTMLBlock(_ content: String, quoteDepth: Int) -> RenderedBlock {
        let attrs = baseAttributes(quoteDepth: quoteDepth)
        return RenderedBlock(
            attributed: NSAttributedString(string: content, attributes: attrs),
            topMargin: 0,
            bottomMargin: 16
        )
    }

    // MARK: Media Attachments (inline .image nodes rendered as block-level attachments)

    private func renderImageAttachment(source: String) -> NSAttributedString {
        let attachment: ImageAttachment
        if let cached = imageAttachmentCache[source] {
            AppLogger(category: "AttachHotPath").info("[IMG][RENDER] REUSE src=\(ImageAttachment.shortSrc(source)) ptr=\(ObjectIdentifier(cached).hashValue & 0xFFFFFF) loaded=\(cached.loadedImage != nil)")
            imgLogger.info("[PsycheImage][RenderAttach] REUSE cached attachment src=\(source) loaded=\(cached.loadedImage != nil) imgSize=\(cached.loadedImage.map { "\($0.size.width)x\($0.size.height)" } ?? "nil")")
            cached.messageId = messageId
            let currentFp = psycheMediaCacheKey(for: source)
            if let loadedFp = cached.loadedFingerprint, loadedFp != currentFp {
                AppLogger(category: "AttachHotPath").info("[IMG][RENDER] FINGERPRINT-DROP src=\(ImageAttachment.shortSrc(source)) old=\(loadedFp) new=\(currentFp) — bitmap invalidated, will reload")
                imgLogger.info("[PsycheImage][RenderAttach] FINGERPRINT CHANGED src=\(source) old=\(loadedFp) new=\(currentFp) — invalidating cached image")
                cached.invalidateLoadedImage()
            }
            attachment = cached
        } else {
            AppLogger(category: "AttachHotPath").info("[IMG][RENDER] CREATE src=\(ImageAttachment.shortSrc(source)) cacheCount=\(self.imageAttachmentCache.count) — fresh ImageAttachment, ObjectIdentifier changed, view WILL be rebuilt")
            imgLogger.info("[PsycheImage][RenderAttach] CREATE new ImageAttachment src=\(source) cacheCount=\(self.imageAttachmentCache.count)")
            attachment = ImageAttachment(source: source, theme: theme, messageId: messageId)
            imageAttachmentCache[source] = attachment
        }
        let result = NSMutableAttributedString(attachment: attachment)
        result.addAttribute(.font, value: theme.baseFont, range: NSRange(location: 0, length: result.length))
        return result
    }

    private func renderVideoAttachment(source: String) -> NSAttributedString {
        let attachment: VideoAttachment
        if let cached = videoAttachmentCache[source] {
            attachment = cached
        } else {
            attachment = VideoAttachment(source: source, theme: theme)
            videoAttachmentCache[source] = attachment
        }
        let result = NSMutableAttributedString(attachment: attachment)
        result.addAttribute(.font, value: theme.baseFont, range: NSRange(location: 0, length: result.length))
        return result
    }

    private func renderAudioAttachment(source: String) -> NSAttributedString {
        let attachment: AudioAttachment
        if let cached = audioAttachmentCache[source] {
            attachment = cached
        } else {
            attachment = AudioAttachment(source: source, theme: theme)
            audioAttachmentCache[source] = attachment
        }
        let result = NSMutableAttributedString(attachment: attachment)
        result.addAttribute(.font, value: theme.baseFont, range: NSRange(location: 0, length: result.length))
        return result
    }

    // MARK: Inline Rendering

    /// Build the URL stored in a markdown link's `.link` attribute, undoing a double percent-encoding when
    /// present.
    private func normalizedLinkURL(from destination: String) -> URL? {
        let fallback = URL(string: destination)
        guard destination.hasPrefix("psyche://") else {
            return fallback
        }
        guard let base = fallback else {
            return encodeRawPsycheURL(destination)
        }
        guard base.path.contains("%"),
              let once = destination.removingPercentEncoding,
              once.hasPrefix("psyche://"),
              let fixed = URL(string: once) else {
            return base
        }
        return fixed
    }


    private func renderInlines(_ inlines: [InlineNode], baseAttributes attrs: [NSAttributedString.Key: Any]) -> NSAttributedString {
        let result = NSMutableAttributedString()
        for (i, inline) in inlines.enumerated() {
            if case .softBreak = inline, Self.isImage(at: i - 1, in: inlines) || Self.isImage(at: i + 1, in: inlines) {
                result.append(NSAttributedString(string: "\u{2028}", attributes: attrs))
                continue
            }
            result.append(renderInline(inline, attributes: attrs))
        }
        return result
    }

    private static func isImage(at index: Int, in inlines: [InlineNode]) -> Bool {
        guard inlines.indices.contains(index), case .image = inlines[index] else { return false }
        return true
    }

    /// Insert zero-width spaces after the separators inside an inline code span so TextKit can wrap a long
    /// token.
    static func breakableInlineCode(_ code: String) -> String {
        guard code.count > 24 else { return code }
        var out = ""
        out.reserveCapacity(code.count * 2)
        for ch in code {
            out.append(ch)
            if ch == "/" || ch == "_" || ch == "-" || ch == "." {
                out.append("\u{200B}")
            }
        }
        return out
    }

    private func renderInline(_ node: InlineNode, attributes attrs: [NSAttributedString.Key: Any]) -> NSAttributedString {
        switch node {
        case .text(let text):
            return NSAttributedString(string: text, attributes: attrs)

        case .code(let code):
            var codeAttrs = attrs
            let contextFont = attrs[.font] as? UIFont
            let codeFont = theme.inlineCodeFont(matching: contextFont)
            codeAttrs[.font] = codeFont
            if let ctx = contextFont {
                let offset = (ctx.xHeight - codeFont.xHeight) / 2
                if abs(offset) > 0.25 { codeAttrs[.baselineOffset] = offset }
            }
            codeAttrs[.foregroundColor] = theme.inlineCodeColor
            codeAttrs[.inlineCodeBackground] = true
            codeAttrs[.inlineCodeText] = code
            codeAttrs[.backgroundColor] = theme.inlineCodeBackground
            let span = NSAttributedString(string: "\u{200A}\(Self.breakableInlineCode(code))\u{200A}",
                                          attributes: codeAttrs)
            let joined = NSMutableAttributedString(string: "\u{200A}", attributes: attrs)
            joined.append(span)
            return joined

        case .emphasis(let children):
            var emphAttrs = attrs
            if let font = attrs[.font] as? UIFont {
                emphAttrs[.font] = font.withTraits(.traitItalic)
            }
            return renderInlines(children, baseAttributes: emphAttrs)

        case .strong(let children):
            var strongAttrs = attrs
            if let font = attrs[.font] as? UIFont {
                let descriptor = font.fontDescriptor.addingAttributes([
                    .traits: [UIFontDescriptor.TraitKey.weight: UIFont.Weight.bold]
                ])
                strongAttrs[.font] = UIFont(descriptor: descriptor, size: font.pointSize)
            }
            return renderInlines(children, baseAttributes: strongAttrs)

        case .strikethrough(let children):
            var strikeAttrs = attrs
            strikeAttrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
            return renderInlines(children, baseAttributes: strikeAttrs)

        case .link(let destination, let children):
            var linkAttrs = attrs
            if let url = normalizedLinkURL(from: destination) {
                linkAttrs[.link] = url
            }
            linkAttrs[.foregroundColor] = theme.linkColor
            linkAttrs[.underlineStyle] = NSUnderlineStyle.single.rawValue
            return renderInlines(children, baseAttributes: linkAttrs)

        case .image(let source, let children):
            let ext = URL(string: source)?.pathExtension.lowercased() ?? ""
            let altText = children.plainText
            imgLogger.info("[PsycheImage][InlineParse] .image node src=\(source) ext=\(ext) alt=\(altText)")
            if nativeAudioExts.contains(ext) {
                return renderAudioAttachment(source: source)
            } else if nativeVideoExts.contains(ext) {
                return renderVideoAttachment(source: source)
            } else if nativeImageExts.contains(ext) || ext.isEmpty {
                imgLogger.info("[PsycheImage][InlineParse] routing to IMAGE attachment src=\(source)")
                return renderImageAttachment(source: source)
            } else {
                imgLogger.info("[PsycheImage][InlineParse] unknown ext=\(ext), routing to IMAGE attachment (best guess) src=\(source)")
                return renderImageAttachment(source: source)
            }

        case .html(let html):
            return NSAttributedString(string: html, attributes: attrs)

        case .softBreak:
            return NSAttributedString(string: " ", attributes: attrs)

        case .lineBreak:
            return NSAttributedString(string: "\n", attributes: attrs)

        case .inlineMath(let latex):
            return renderInlineMathAttachment(latex: latex)
        }
    }

    // MARK: Helpers

    /// Per-depth indent: 3pt bar + 10pt leading padding (matches psycheChat blockquote padding).
    private static let quoteIndentPerLevel: CGFloat = 13
    private static let listIndentPerLevel: CGFloat = 24

    private func baseAttributes(quoteDepth: Int) -> [NSAttributedString.Key: Any] {
        var attrs: [NSAttributedString.Key: Any] = [
            .font: theme.baseFont,
            .foregroundColor: quoteDepth > 0 ? theme.secondaryLabelColor : theme.labelColor,
        ]
        let style = NSMutableParagraphStyle()
        style.lineSpacing = quoteDepth > 0 ? quoteLineSpacing : bodyLineSpacing
        if quoteDepth > 0 {
            attrs[.blockquoteDepth] = quoteDepth
            let indent = CGFloat(quoteDepth) * Self.quoteIndentPerLevel
            style.headIndent = indent
            style.firstLineHeadIndent = indent
        }
        attrs[.paragraphStyle] = style
        return attrs
    }

    // MARK: Math Attachments

    private func renderMathBlockAttachment(latex: String) -> RenderedBlock {
        let key = "D:\(Int(theme.baseFontSize)):" + latex
        let attachment: MathAttachment
        if let cached = mathAttachmentCache[key] {
            attachment = cached
        } else {
            attachment = MathAttachment(latex: latex, isBlock: true, theme: theme)
            mathAttachmentCache[key] = attachment
        }
        let result = NSMutableAttributedString(attachment: attachment)
        result.addAttribute(.font, value: theme.baseFont, range: NSRange(location: 0, length: result.length))
        return RenderedBlock(attributed: result, topMargin: bodyLineSpacing, bottomMargin: bodyLineSpacing, isBlockAttachment: true)
    }

    private func renderInlineMathAttachment(latex: String) -> NSAttributedString {
        let key = "I:\(Int(theme.baseFontSize)):" + latex
        let attachment: MathAttachment
        if let cached = mathAttachmentCache[key] {
            attachment = cached
        } else {
            attachment = MathAttachment(latex: latex, isBlock: false, theme: theme)
            mathAttachmentCache[key] = attachment
        }
        let result = NSMutableAttributedString(attachment: attachment)
        result.addAttribute(.font, value: theme.baseFont, range: NSRange(location: 0, length: result.length))
        return result
    }
}
