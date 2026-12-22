//
//  SelectableMarkdownView+Sizing.swift
//  Psyche
//

import AVFoundation
import Combine
import CoreText
import Photos
import SwiftUI
import UIKit

extension SelectableMarkdownView {
    /// Measure attributed-string height with bare CoreText `CTFramesetter` instead of
    /// `NSAttributedString.boundingRect` (which wraps TextKit1 / `NSLayoutManager` and has near-O(n²) cost
    /// in line count.
    static func ctFramesetterHeight(for attrStr: NSAttributedString, width: CGFloat) -> CGFloat {
        guard attrStr.length > 0, width > 0 else { return 0 }
        let framesetter = CTFramesetterCreateWithAttributedString(attrStr)
        let constraint = CGSize(width: width, height: .greatestFiniteMagnitude)
        let size = CTFramesetterSuggestFrameSizeWithConstraints(
            framesetter,
            CFRange(location: 0, length: 0),
            nil,
            constraint,
            nil
        )
        return ceil(size.height)
    }

    @available(iOS 16.0, *)
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: SelectableMarkdownTextView, context: Context) -> CGSize? {
        #if DEBUG
        let sizingStart = CACurrentMediaTime()
        defer {
            let ms = (CACurrentMediaTime() - sizingStart) * 1000
            if ms >= 2, ScrollMetricsRecorder.shared.isEnabled {
                ScrollMetricsRecorder.shared.record(kind: "mdv", a: ms, b: Double(proposal.width ?? -1),
                    src: "size", note: "chars=\(uiView.textStorage.length)")
            }
        }
        #endif
        let width = proposal.width ?? UIScreen.main.bounds.width
        let renderWidthNow = uiView.bounds.width
        let isNonRenderWidth = proposal.width == nil
            || (renderWidthNow > 0 && abs(width - renderWidthNow) >= 0.5)
        if isNonRenderWidth { TableAttachment.nonRenderWidthMeasureDepth += 1 }
        defer { if isNonRenderWidth { TableAttachment.nonRenderWidthMeasureDepth -= 1 } }
        let bindingLen = (markdown as NSString).length
        let storageLen = uiView.textStorage.length

        let coord = context.coordinator
        coord.sizeThatFitsCallCount &+= 1
        let callIdx = coord.sizeThatFitsCallCount
        let t0 = CFAbsoluteTimeGetCurrent()

        let widthKey = Int(width.rounded())
        if bindingLen == coord.cachedSizeMarkdownCount,
           let cachedHeight = coord.cachedSizes[widthKey] {
            coord.sizeThatFitsCacheHitCount &+= 1
            if callIdx % 50 == 0 {
            }
            return CGSize(width: width, height: cachedHeight)
        }

        if bindingLen == coord.cachedSizeMarkdownCount,
           bindingLen == storageLen,
           !coord.cachedSizes.isEmpty {
            var nearestHeight: CGFloat?
            var nearestDelta = Int.max
            for (bucket, h) in coord.cachedSizes {
                let delta = abs(bucket - widthKey)
                if delta <= 2, delta < nearestDelta {
                    nearestDelta = delta
                    nearestHeight = h
                }
            }
            if let nearestHeight {
                coord.sizeThatFitsCacheHitCount &+= 1
                coord.cachedSizes[widthKey] = nearestHeight
                if coord.cachedSizes.count > 4, let firstKey = coord.cachedSizes.keys.first {
                    coord.cachedSizes.removeValue(forKey: firstKey)
                }
                return CGSize(width: width, height: nearestHeight)
            }
        }

        let useMeasureTextView = bindingLen != storageLen
        let disableStreamEst = true
        if !disableStreamEst,
           useMeasureTextView,
           let prevHeight = coord.lastFullMeasureHeight[widthKey],
           coord.lastFullMeasureBindingLen >= 64,
           prevHeight >= 30,
           bindingLen > coord.lastFullMeasureBindingLen,
           bindingLen - coord.lastFullMeasureBindingLen < 128 {
            let prevLen = coord.lastFullMeasureBindingLen
            let pxPerChar = prevHeight / CGFloat(prevLen)
            let delta = CGFloat(bindingLen - prevLen)
            let rawEstimate = prevHeight + delta * pxPerChar
            let estimated = min(rawEstimate, prevHeight * 1.5, 1200)
            return CGSize(width: width, height: estimated)
        }

        if bindingLen != coord.cachedSizeMarkdownCount {
            coord.cachedSizes.removeAll(keepingCapacity: true)
            coord.cachedSizeMarkdownCount = bindingLen
        }

        let measuringTextView: SelectableMarkdownTextView
        if useMeasureTextView {
            let preHasTable: Bool = {
                guard let pre = cachedAttributedString, pre.length > 0 else { return false }
                var found = false
                pre.enumerateAttribute(.attachment, in: NSRange(location: 0, length: pre.length), options: []) { value, _, stop in
                    if value is TableAttachment { found = true; stop.pointee = true }
                }
                return found
            }()
            let pending: NSAttributedString
            if let pre = cachedAttributedString, !preHasTable {
                pending = pre
            } else {
                let _isFinalisedSTF = cachedAttributedString != nil || cachedContent != nil
                let split = _isFinalisedSTF
                    ? (prefix: markdown, plainSuffix: "")
                    : splitStreamingTableTail(markdown)
                let preparedPrefix = prepareMarkdownForRender(split.prefix)
                let blocks = MarkdownContent(preparedPrefix).blocks
                coord.renderer.messageId = messageId
                coord.renderer.blockId = blockId
                let rendered = autoreleasepool { coord.renderer.render(blocks: blocks) }
                if split.plainSuffix.isEmpty {
                    pending = rendered
                } else {
                    let mut = NSMutableAttributedString(attributedString: rendered)
                    let suffixAttrs: [NSAttributedString.Key: Any] = [
                        .font: UIFont.systemFont(ofSize: FontSettings.shared.scaledMessage(16.5)),
                        .foregroundColor: UIColor.label,
                    ]
                    mut.append(NSAttributedString(string: split.plainSuffix, attributes: suffixAttrs))
                    pending = mut
                }
            }
            var hasAnyAttachment = false
            pending.enumerateAttribute(.attachment, in: NSRange(location: 0, length: pending.length), options: []) { v, _, stop in
                if v != nil { hasAnyAttachment = true; stop.pointee = true }
            }
            if !hasAnyAttachment {
                let finalizedSTF = cachedAttributedString != nil || cachedContent != nil
                let h: CGFloat
                if finalizedSTF, pending.length <= 8000,
                   let mtv = coord.measureTextView as? SelectableMarkdownTextView {
                    mtv.attributedText = pending
                    h = ceil(mtv.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height)
                } else {
                    let textHeight = Self.ctFramesetterHeight(for: pending, width: width)
                    let inset = uiView.textContainerInset.top + uiView.textContainerInset.bottom
                    h = textHeight + inset
                }
                coord.cachedSizes[widthKey] = h
                coord.cachedSizeMarkdownCount = bindingLen
                if bindingLen > 0 {
                    coord.lastFullMeasureBindingLen = bindingLen
                    coord.lastFullMeasureHeight[widthKey] = h
                    coord.lastFullMeasureAt = CFAbsoluteTimeGetCurrent()
                }
                let _renderW = uiView.bounds.width
                if _renderW <= 0 || abs(width - _renderW) < 0.5 {
                    uiView.lastComputedHeight = h
                }
                return CGSize(width: width, height: h)
            }
            let mtv = coord.measureTextView as? SelectableMarkdownTextView ?? coord.measureTextView as! SelectableMarkdownTextView
            mtv.attributedText = pending
            #if DEBUG
            MarkdownSnapshotCollector.captureIfEnabled(
                textView: mtv,
                phase: "afterMtv.setAttributedText",
                messageId: context.coordinator.renderer.messageId?.uuidString,
                isMeasureView: true
            )
            #endif
            measuringTextView = mtv
        } else {
            measuringTextView = uiView

            let liveStorage = uiView.textStorage
            if liveStorage.length > 0 {
                var hasAnyAttachment = false
                liveStorage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: liveStorage.length), options: []) { v, _, stop in
                    if v != nil { hasAnyAttachment = true; stop.pointee = true }
                }
                if !hasAnyAttachment {
                    let finalizedCommitted = cachedAttributedString != nil || cachedContent != nil
                    let h: CGFloat
                    if finalizedCommitted, liveStorage.length <= 8000,
                       let mtv = coord.measureTextView as? SelectableMarkdownTextView {
                        mtv.attributedText = liveStorage
                        h = ceil(mtv.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height)
                    } else {
                        let textHeight = Self.ctFramesetterHeight(for: liveStorage, width: width)
                        let inset = uiView.textContainerInset.top + uiView.textContainerInset.bottom
                        h = textHeight + inset
                    }
                    coord.cachedSizes[widthKey] = h
                    if coord.cachedSizes.count > 4, let firstKey = coord.cachedSizes.keys.first {
                        coord.cachedSizes.removeValue(forKey: firstKey)
                    }
                    coord.cachedSizeMarkdownCount = bindingLen
                    if bindingLen > 0 {
                        coord.lastFullMeasureBindingLen = bindingLen
                        coord.lastFullMeasureHeight[widthKey] = h
                        coord.lastFullMeasureAt = CFAbsoluteTimeGetCurrent()
                        if coord.lastFullMeasureHeight.count > 4, let firstKey = coord.lastFullMeasureHeight.keys.first {
                            coord.lastFullMeasureHeight.removeValue(forKey: firstKey)
                        }
                    }
                    let renderW = uiView.bounds.width
                    if renderW <= 0 || abs(width - renderW) < 0.5 {
                        uiView.lastComputedHeight = h
                    }
                    let totalMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000
                    coord.sizeThatFitsTotalMs += totalMs
                    #if DEBUG
                    Self.recordSTF(elapsedMs: totalMs, msgId: messageId, attrLen: bindingLen)
                    #endif
                    return CGSize(width: width, height: h)
                }
            }
        }

        let tc = measuringTextView.textContainer
        let oldWidth = tc.size.width
        let renderW = measuringTextView.bounds.width
        let isRenderWidth = renderW > 0 && abs(width - renderW) < 0.5
        let widthChanged = abs(width - oldWidth) > 0.5
        if widthChanged && (isRenderWidth || renderW <= 0 || useMeasureTextView) {
            tc.size = CGSize(width: width, height: .greatestFiniteMagnitude)
        }

        let tSize = CFAbsoluteTimeGetCurrent()
        let size = measuringTextView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        let sizeMs = (CFAbsoluteTimeGetCurrent() - tSize) * 1000

        if tc.size.height < CGFloat.greatestFiniteMagnitude {
            tc.size.height = CGFloat.greatestFiniteMagnitude
        }

        if isRenderWidth || renderW <= 0 {
            uiView.lastComputedHeight = size.height
        }

        coord.cachedSizes[widthKey] = size.height
        if coord.cachedSizes.count > 4 {
            if let firstKey = coord.cachedSizes.keys.first {
                coord.cachedSizes.removeValue(forKey: firstKey)
            }
        }

        if bindingLen > 0 && size.height > 0 {
            coord.lastFullMeasureBindingLen = bindingLen
            coord.lastFullMeasureHeight[widthKey] = size.height
            coord.lastFullMeasureAt = CFAbsoluteTimeGetCurrent()
            if coord.lastFullMeasureHeight.count > 4 {
                if let firstKey = coord.lastFullMeasureHeight.keys.first {
                    coord.lastFullMeasureHeight.removeValue(forKey: firstKey)
                }
            }
        }

        let totalMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000
        coord.sizeThatFitsTotalMs += totalMs

        if totalMs >= 50 || callIdx % 100 == 0 {
            let widthDelta = Int((width - oldWidth).rounded())
            let level: String
            if totalMs >= 200 { level = "🔥🔥" }
            else if totalMs >= 50 { level = "🔥" }
            else { level = "" }
            Self.stfLogger.info("[STF] #\(callIdx) MISS\(level) w=\(widthKey) (Δ\(widthDelta)) len=\(bindingLen) wChg=\(widthChanged ? 1 : 0) stf=\(String(format: "%.1f", sizeMs))ms total=\(String(format: "%.1f", totalMs))ms buckets=\(coord.cachedSizes.count) cumulative=\(String(format: "%.0f", coord.sizeThatFitsTotalMs))ms hits=\(coord.sizeThatFitsCacheHitCount)/\(callIdx)")
        }

        if bindingLen >= 10_000 && totalMs >= 100 {
            Self.stfLogger.warning("[STF] ⚠️ LONG-TEXT SLOW len=\(bindingLen) totalMs=\(String(format: "%.1f", totalMs)) — repeated calls of this size can trigger 0x8BADF00D")
        }

        #if DEBUG
        Self.recordSTF(elapsedMs: totalMs, msgId: messageId, attrLen: bindingLen)
        #endif

        #if DEBUG
        let stfMid = context.coordinator.renderer.messageId?.uuidString
        let isMeasure = (measuringTextView !== uiView)
        MarkdownSnapshotCollector.captureIfEnabled(
            textView: measuringTextView,
            phase: isMeasure ? "afterSizeThatFits.mtv" : "afterSizeThatFits.live",
            messageId: stfMid,
            isMeasureView: isMeasure,
            sizeThatFitsResult: CGSize(width: width, height: size.height)
        )
        #endif

        return CGSize(width: width, height: size.height)
    }

    private static let stfLogger = AppLogger(category: "SelectableMarkdownSTF")
    #if DEBUG
    static let watchdogProbe = AppLogger(category: "WatchdogProbe")
    #endif
}
