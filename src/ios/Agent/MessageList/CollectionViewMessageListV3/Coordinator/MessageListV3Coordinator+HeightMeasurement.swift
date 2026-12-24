//
//  MessageListV3Coordinator+HeightMeasurement.swift
//  Psyche - V3 chat message list (Agent/MessageList/CollectionViewMessageListV3)
//
//  Exact height precalc: attributed-string text heights (HeightLRU cache)
//  and user-bubble heights.
//
//  Seam: one `extension CollectionViewMessageListV3.Coordinator`. Members keep
//  the 8-space indent of the class body they came from, so text searches and
//  the source-pinning tests in PsycheTests/Standalone still match. Stored state
//  is declared in MessageListV3Coordinator.swift (search "Stored state of
//  +HeightMeasurement" there, or the prelude at the top of the class).
//
//  File map and split rules: CollectionViewMessageListV3.swift (this folder).
//

import SwiftUI
import UIKit
import Combine
import UniformTypeIdentifiers

extension CollectionViewMessageListV3.Coordinator {

        // MARK: - Accurate Height Measurement

        /// Measure the rendered height of an NSAttributedString using TextKit's
        /// full layout engine (NSLayoutManager + NSTextContainer). This correctly
        /// handles NSTextAttachment subclasses (tables, code blocks, images) by
        /// calling attachmentBounds() during layout, unlike boundingRect() which
        /// uses the attachment's 1×1px placeholder image.
        /// [T-ios-decel-inv-estimate-calibration] Measure with the REAL render
        /// engine: an offscreen SelectableMarkdownTextView (PsycheLayoutManager +
        /// 4/4 textContainerInset), exactly what the live cell hosts. The
        /// previous bare-NSLayoutManager measure drifted +4..+21pt on ~30% of
        /// blocks (multi-paragraph / emoji-heading content) — debug.measureCompare
        /// ground truth showed the drift is engine-internal (usesFontLeading was
        /// ruled out: identical results), so no formula over the bare engine can
        /// close it. Measuring with the same engine is exact BY CONSTRUCTION.
        /// Cost: avg 1.4ms/block (vs 0.67ms bare), cached by content in
        /// attrStringHeightCache (see HeightCacheKey — keyed on the markdown
        /// source plus width and font size, NOT the attributed string's
        /// identity), main-thread only (seed loop already is).
        ///
        /// Includes the text view’s 8pt vertical insets. BotBubbleMetrics
        /// adds the remaining SwiftUI padding and the avatar height floor.
        static func measureAttributedStringHeight(_ attrStr: NSAttributedString, width: CGFloat) -> CGFloat {
            // Watchdog guard: UITextView.sizeThatFits is near-O(n²) in line
            // count (the 29k-char / 8-10s SLOW MEASURE history,
            // T-ios-longreply-boundingRect-watchdog). Above the cap, fall back
            // to the linear bare-NSLayoutManager measure and accept its small
            // drift — on a 10000pt+ cell a ±20pt error is invisible.
            guard attrStr.length <= 8000 else {
                let storage = NSTextStorage(attributedString: attrStr)
                let container = NSTextContainer(size: CGSize(width: width, height: .greatestFiniteMagnitude))
                container.lineFragmentPadding = 0
                let lm = NSLayoutManager()
                lm.addTextContainer(container)
                storage.addLayoutManager(lm)
                lm.ensureLayout(for: container)
                // +8 = the text view insets the tv path includes natively.
                return ceil(lm.usedRect(for: container).height) + 8
            }
            measureTextView.attributedText = attrStr
            let size = measureTextView.sizeThatFits(
                CGSize(width: width, height: .greatestFiniteMagnitude))
            return ceil(size.height)
        }

        /// Shared offscreen measurement text view (main-thread only).
        private static let measureTextView = SelectableMarkdownTextView()

        /// [T-ios-user-msg-estimate-tail-jitter] Accurate height for a USER
        /// message cell, measured with the SAME font / wrap width / paddings as
        /// `ChatMessageRow.userRow` renders, so the precalc lands the cell at its
        /// true height (the coarse char-count estimator was ~10pt short, which
        /// grew contentSize mid-decel and caused the stop-then-twitch tail jank).
        /// Returns nil for attachment-only / empty text (caller falls back to the
        /// coarse estimate). Cached by content|width|fontsize.
        ///
        static func measureUserBubbleHeight(for message: ChatMessage, cvWidth: CGFloat,
                                            cache: inout [String: CGFloat]) -> CGFloat? {
            // [T-p3-agent-callback-cell] Callback cards have a fixed height.
            if message.agentCallback != nil { return AgentCallbackCellView.rowHeight }
            // [bot-handoff-card] Delegation cards have a fixed height per
            // disclosure state (same metrics the SwiftUI card uses), so the
            // precalc needs no TextKit measurement.
            if message.botHandoffEnvelope != nil {
                return BotHandoffCardMetrics.rowHeight(expanded: message.isBotHandoffExpanded)
            }
            // The same text the bubble shows (userDisplayText), so the
            // measured height matches it. [T-user-bubble-reminder-strip]
            let text = SystemReminderStripper.userBubbleText(message.content)

            let attachCount = message.attachments.isEmpty
                ? message.inputAttachments.count : message.attachments.count

            // [T-ios-user-attach-estimate-mismatch] Attachment tile block, from
            // the SAME constants the renderer uses (UserAttachmentList).
            //
            // This was `rows * 70 + 6` with a `70`-pitch row count, while the
            // renderer draws 64pt tiles with 6pt FlowLayout spacing — a +6pt
            // over-estimate per row on EVERY image bubble, and a row-count
            // disagreement near width boundaries. `70` appeared nowhere in the
            // rendering code; it was estimator-only drift.
            let fontSize = FontSettings.shared.scaledMessage(16.5)
            let usableTextWidth = UserMessageBubbleMetrics.textWidth(cvWidth, queued: message.isQueued)
            let attachH = UserAttachmentTileMetrics.blockHeight(
                count: attachCount,
                availableWidth: UserMessageBubbleMetrics.contentWidth(cvWidth)
            )

            guard !text.isEmpty else {
                // Attachment-only message: return tiles height if any, else nil
                // so the caller uses the coarse estimate (covers oddball cases).
                return attachCount > 0 ? attachH : nil
            }

            // `usableTextWidth` is part of the key, so the queued vs sent forms
            // (which differ by the withdraw button and gap) can't share a cached
            // measurement — the entry is invalidated implicitly when the queue
            // drains. Stated here because that is load-bearing, not incidental.
            let key = "\(usableTextWidth)|\(fontSize)|\(attachCount)|\(text.hashValue)"
            if let cached = cache[key] {
                return cached
            }

            // Precalculation is an estimate. SwiftUI still self-sizes the row.
            let font = UIFont.systemFont(ofSize: fontSize)
            let attr = NSAttributedString(string: text, attributes: [.font: font])
            let bounds = attr.boundingRect(
                with: CGSize(width: usableTextWidth, height: .greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                context: nil
            )
            let textH = ceil(bounds.height)
            let total = textH + 2 * UserMessageBubbleMetrics.verticalPadding + attachH
            cache[key] = total
            #if DEBUG
            // [BottomGapDiag][user-bubble-estimate] Cheap trace of what this
            // estimator produced; pairs with [BottomGapDiag][seed-drift] at the
            // PLAF site, which prints the height the cell ACTUALLY needs. The
            // two together are what localised the constant 7pt row chrome, and
            // they stay as the regression tripwire (a future +N drift shows up
            // as a non-zero delta immediately).
            AppLogger(category: "BottomGapDiag").info(
                "[BottomGapDiag][user-bubble-estimate] chars=\(text.count) "
                + "textH=\(String(format: "%.1f", textH)) attachH=\(String(format: "%.1f", attachH)) "
                + "total=\(String(format: "%.1f", total)) "
                + "w=\(String(format: "%.0f", usableTextWidth))")
            #endif
            return total
        }
}
