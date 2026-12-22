//
//  MessageListV3Coordinator+DecelDisplayLink.swift
//  Psyche
//

import SwiftUI
import UIKit
import Combine
import UniformTypeIdentifiers

extension CollectionViewMessageListV3.Coordinator {

        // MARK: - [DecelDisplayLink] CADisplayLink frame meter (DEBUG only)
        #if DEBUG
        @objc private func decelDisplayLinkTick(_ link: CADisplayLink) {
            if decelDLLastTimestamp == 0 {
                decelDLLastTimestamp = link.timestamp
                decelDLExpectedMs = (link.targetTimestamp - link.timestamp) * 1000
                return
            }
            let gapMs = (link.timestamp - decelDLLastTimestamp) * 1000
            decelDLLastTimestamp = link.timestamp
            decelDLFrames += 1
            if gapMs < decelDLMinGapMs { decelDLMinGapMs = gapMs }
            if gapMs > decelDLMaxGapMs { decelDLMaxGapMs = gapMs }
            let dropThreshold = decelDLExpectedMs * 1.5
            if gapMs > dropThreshold {
                decelDLDrops += 1
                let cv = viewController?.collectionView
                let off = cv?.contentOffset.y ?? 0
                let sinceStart = (CACurrentMediaTime() - decelStartTime) * 1000
                let dropped = Int((gapMs / decelDLExpectedMs).rounded()) - 1
                AppLogger(category: "ScrollDecel").warning("[DecelDisplayLink][DROP] +\(String(format: "%.0f", sinceStart))ms into decel gap=\(String(format: "%.1f", gapMs))ms (expected \(String(format: "%.1f", self.decelDLExpectedMs))ms, ~\(dropped) frame(s) dropped) offset=\(String(format: "%.0f", off)) remainToTarget=\(String(format: "%.0f", self.decelTargetOffset - off)) frame#\(self.decelDLFrames)")
            }
        }

        func startDecelDisplayLink() {
            stopDecelDisplayLink()
            decelDLLastTimestamp = 0
            decelDLFrames = 0
            decelDLDrops = 0
            decelDLMinGapMs = .infinity
            decelDLMaxGapMs = 0
            let link = CADisplayLink(target: self, selector: #selector(decelDisplayLinkTick(_:)))
            link.add(to: .main, forMode: .common)
            decelDisplayLink = link
        }

        func stopDecelDisplayLink() {
            decelDisplayLink?.invalidate()
            decelDisplayLink = nil
        }

        func logDecelDisplayLinkSummary() {
            guard decelDLFrames > 0 else { return }
            let dur = (CACurrentMediaTime() - decelStartTime) * 1000
            let actualFps = decelDLFrames > 0 ? Double(decelDLFrames) / (dur / 1000) : 0
            let minGap = decelDLMinGapMs.isFinite ? decelDLMinGapMs : 0
            AppLogger(category: "ScrollDecel").info("[DecelDisplayLink][SUMMARY] dur=\(String(format: "%.0f", dur))ms frames=\(self.decelDLFrames) drops=\(self.decelDLDrops) actualFps=\(String(format: "%.1f", actualFps)) gapRange=[\(String(format: "%.1f", minGap))..\(String(format: "%.1f", self.decelDLMaxGapMs))]ms expected=\(String(format: "%.1f", self.decelDLExpectedMs))ms")
        }
        #endif
}
