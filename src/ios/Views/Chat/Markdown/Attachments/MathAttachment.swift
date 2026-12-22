//
//  MathAttachment.swift
//  Psyche
//

import AVFoundation
import Combine
import CoreText
import Photos
import SwiftUI
import UIKit

// MARK: - Math Attachment

final class MathAttachment: NSTextAttachment {
    let latex: String
    let isBlock: Bool
    let theme: SelectableMarkdownTheme
    private(set) var renderedImage: UIImage?
    private(set) var renderedSize: CGSize = .zero
    /// [issue #117-4] Baseline offset from the rendered image's bottom edge, straight out of SwiftMath's
    /// typesetter.
    private(set) var renderedBaselineFromBottom: CGFloat = 0
    private var didAttemptRender = false
    private var isKaTeXPending = false
    /// Both SwiftMath and KaTeX failed - show raw LaTeX fallback.
    private(set) var renderFailed = false
    var onLoad: (() -> Void)?

    init(latex: String, isBlock: Bool, theme: SelectableMarkdownTheme) {
        self.latex = latex
        self.isBlock = isBlock
        self.theme = theme
        super.init(data: nil, ofType: nil)
        self.image = Self.transparentImage
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private static let transparentImage: UIImage = {
        UIGraphicsImageRenderer(size: CGSize(width: 1, height: 1)).image { _ in }
    }()

    private static let inlinePlaceholderHeight: CGFloat = 20
    private static let blockPlaceholderHeight: CGFloat = 44

    /// One-shot guard so a failed sync render is not retried on every glyph pass (render() does not cache
    /// failures, so retrying would re-parse per typeset).
    private var didAttemptSyncRender = false

    override func attachmentBounds(for textContainer: NSTextContainer?, proposedLineFragment lineFrag: CGRect, glyphPosition position: CGPoint, characterIndex charIndex: Int) -> CGRect {
        if renderedImage == nil, !renderFailed, !isKaTeXPending,
           !didAttemptSyncRender {
            if Thread.isMainThread {
                didAttemptSyncRender = true
                let result = SwiftMathRenderer.render(latex: latex, displayMode: isBlock, fontSize: theme.baseFontSize)
                    ?? SwiftMathRenderer.renderFallback(latex: latex, displayMode: isBlock, fontSize: theme.baseFontSize)
                if let result {
                    applyResult(result)
                    didAttemptRender = true
                    MathAttachment.syncRenderHits &+= 1
                    if MathAttachment.syncRenderHits <= 5 || MathAttachment.syncRenderHits % 50 == 0 {
                        AppLogger(category: "MathSync").info("[MathSync] SYNC-RENDERED #\(MathAttachment.syncRenderHits) h=\(String(format: "%.1f", result.image.size.height)) isBlock=\(self.isBlock) latex=\(self.latex.prefix(24))")
                    }
                } else {
                    AppLogger(category: "MathSync").info("[MathSync] sync render FAILED (falls to scheduler) latex=\(self.latex.prefix(24))")
                }
            } else {
                MathAttachment.offMainSkips &+= 1
                if MathAttachment.offMainSkips <= 5 || MathAttachment.offMainSkips % 50 == 0 {
                    AppLogger(category: "MathSync").info("[MathSync] OFF-MAIN skip #\(MathAttachment.offMainSkips) — placeholder used in this measurement thread=\(Thread.current)")
                }
            }
        }
        if let img = renderedImage {
            let shown = fittedResult(forLineWidth: lineFrag.width)
            let imgW = min(shown?.size.width ?? img.size.width, lineFrag.width)
            let imgH = shown?.size.height ?? img.size.height
            let renderedBaselineFromBottom = shown?.baselineFromBottom ?? self.renderedBaselineFromBottom
            if isBlock {
                return CGRect(x: 0, y: 0, width: lineFrag.width, height: imgH)
            } else {
                if renderedBaselineFromBottom > 0 {
                    return CGRect(x: 0, y: -renderedBaselineFromBottom, width: imgW, height: imgH)
                }
                let fallbackFont = UIFont.systemFont(ofSize: theme.baseFontSize)
                let approxBaseline = min(abs(fallbackFont.descender) + 1, imgH)
                return CGRect(x: 0, y: -approxBaseline, width: imgW, height: imgH)
            }
        }
        if renderFailed {
            let fallbackFont = UIFont.monospacedSystemFont(ofSize: theme.baseFontSize * 0.85, weight: .regular)
            if isBlock {
                let constraintSize = CGSize(width: lineFrag.width, height: .greatestFiniteMagnitude)
                let textHeight = (latex as NSString).boundingRect(with: constraintSize, options: [.usesLineFragmentOrigin], attributes: [.font: fallbackFont], context: nil).height
                return CGRect(x: 0, y: 0, width: lineFrag.width, height: max(ceil(textHeight), Self.blockPlaceholderHeight))
            } else {
                let textSize = (latex as NSString).size(withAttributes: [.font: fallbackFont])
                let w = min(ceil(textSize.width) + 4, lineFrag.width)
                let h = max(ceil(textSize.height), Self.inlinePlaceholderHeight)
                let lineHeight = ceil(textSize.height)
                let baselineFromBottom = abs(fallbackFont.descender) + max(0, h - lineHeight)
                return CGRect(x: 0, y: -baselineFromBottom, width: w, height: h)
            }
        }
        if isBlock {
            return CGRect(x: 0, y: 0, width: lineFrag.width, height: Self.blockPlaceholderHeight)
        }
        return CGRect(x: 0, y: 0, width: 40, height: Self.inlinePlaceholderHeight)
    }

    /// Enqueue this attachment for async rendering.
    func beginRenderingIfNeeded() {
        MathAttachment.beginCount &+= 1
        if MathAttachment.beginCount <= 3 || MathAttachment.beginCount % 50 == 0 {
            AppLogger(category: "MathSched").info("[MathSched] beginRenderingIfNeeded #\(MathAttachment.beginCount) rendered=\(renderedImage != nil) attempted=\(didAttemptRender) katex=\(isKaTeXPending) isBlock=\(isBlock) latex=\(latex.prefix(30))")
        }
        guard renderedImage == nil, !didAttemptRender, !isKaTeXPending else { return }
        didAttemptRender = true
        MathRenderScheduler.shared.enqueue(self)
    }

    nonisolated(unsafe) static var beginCount: Int = 0
    nonisolated(unsafe) static var syncRenderHits: Int = 0
    nonisolated(unsafe) static var offMainSkips: Int = 0

    /// Synchronous render body.
    func performRender() {
        if let result = SwiftMathRenderer.render(latex: latex, displayMode: isBlock, fontSize: theme.baseFontSize) {
            applyResult(result)
        } else if let fallback = SwiftMathRenderer.renderFallback(latex: latex, displayMode: isBlock, fontSize: theme.baseFontSize) {
            applyResult(fallback)
        } else {
            renderFailed = true
        }
        onLoad?()
    }

    /// The re-laid-out formula for the current line width, when the rendered one is wider than the line.
    private var fitted: (width: CGFloat, result: SwiftMathRenderResult)?

    /// Image the overlay view should show: the fitted copy when there is one.
    private var displayImage: UIImage? { fitted?.result.image ?? renderedImage }

    private func fittedResult(forLineWidth width: CGFloat) -> SwiftMathRenderResult? {
        if width >= 100_000 { return fitted?.result }
        guard width > 0, let img = renderedImage, img.size.width > width + 0.5 else {
            if Thread.isMainThread, fitted != nil {
                fitted = nil
                needsViewRebuild = true
                if inlineDrawable { self.image = renderedImage }
            }
            return nil
        }
        if let f = fitted, abs(f.width - width) < 0.5 { return f.result }
        guard let r = SwiftMathRenderer.renderFitting(latex: latex, displayMode: isBlock,
                                                      fontSize: theme.baseFontSize, maxWidth: width) else { return nil }
        if Thread.isMainThread {
            fitted = (width, r)
            needsViewRebuild = true
            if inlineDrawable { self.image = r.image }
        }
        return r
    }

    private func applyResult(_ result: SwiftMathRenderResult) {
        fitted = nil
        renderedImage = result.image
        renderedSize = result.size
        renderedBaselineFromBottom = result.baselineFromBottom
        if inlineDrawable {
            self.image = result.image
        }
    }

    /// When true, `performRender` writes the rendered image into `NSTextAttachment.image` so UILabel /
    /// UITextView draw the formula via TextKit.
    var inlineDrawable: Bool = false

    /// Drop the rendered bitmap so the next pass re-renders it in the current interface style.
    func invalidateRenderForInterfaceStyleChange() {
        guard renderedImage != nil else { return }
        renderedImage = nil
        renderedSize = .zero
        renderedBaselineFromBottom = 0
        fitted = nil
        didAttemptRender = false
        didAttemptSyncRender = false
        if inlineDrawable { self.image = nil }
        needsViewRebuild = true
    }

    /// Set when the cached bitmap was dropped and the overlay view built from it must be discarded too.
    var needsViewRebuild: Bool = false

    func makeView(width: CGFloat) -> UIView {
        if renderedImage == nil && !didAttemptRender && !isKaTeXPending {
            beginRenderingIfNeeded()
        }

        if let img = displayImage {
            let imgW = img.size.width
            let imgH = img.size.height
            let imgView = UIImageView(image: img)
            imgView.contentMode = .scaleAspectFit
            if isBlock {
                let clampedW = min(imgW, width)
                let container = UIView(frame: CGRect(x: 0, y: 0, width: width, height: imgH))
                imgView.frame = CGRect(x: (width - clampedW) / 2, y: 0, width: clampedW, height: imgH)
                container.addSubview(imgView)
                return container
            } else {
                imgView.frame = CGRect(x: 0, y: 0, width: imgW, height: imgH)
                return imgView
            }
        }
        let label = UILabel()
        label.text = latex
        label.font = .monospacedSystemFont(ofSize: theme.baseFontSize * 0.85, weight: .regular)
        label.textColor = theme.secondaryLabelColor
        label.numberOfLines = 0
        if isBlock {
            label.textAlignment = .center
            let fittingSize = label.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
            let height = max(ceil(fittingSize.height), Self.blockPlaceholderHeight)
            label.frame = CGRect(x: 0, y: 0, width: width, height: height)
        } else {
            label.sizeToFit()
            label.frame = CGRect(x: 0, y: 0, width: min(label.frame.width, width), height: max(label.frame.height, Self.inlinePlaceholderHeight))
        }
        return label
    }
}
