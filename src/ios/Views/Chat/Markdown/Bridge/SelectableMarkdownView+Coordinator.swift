//
//  SelectableMarkdownView+Coordinator.swift
//  Psyche
//

import AVFoundation
import Combine
import CoreText
import Photos
import SwiftUI
import UIKit

extension SelectableMarkdownView {
    // MARK: Coordinator

    @objc(PsycheSelectableMarkdownCoordinator)
    final class Coordinator: NSObject, UITextViewDelegate {
        var lastMarkdown: String = ""
        var lastRenderedContentHash: Int? = nil
        /// Identity of the content this coordinator's text view is currently showing - `blockId` when the
        /// caller renders per-block (V3 cell-per-block), else `messageId`.
        var lastContentId: UUID? = nil
        /// [FGReload] Markdown whose render was skipped because the app was not `.active`.
        var pendingMarkdown: String? = nil
        /// Re-invokes the live `updateUIView` render path for the deferred markdown.
        private var replayDeferredRender: (() -> Void)?

        /// Arms the foreground-replay path.
        func deferRender(_ markdown: String, replay: @escaping () -> Void) {
            pendingMarkdown = markdown
            replayDeferredRender = replay
        }

        private var foregroundObserver: NSObjectProtocol?
        private var resignActiveObserver: NSObjectProtocol?
        /// Wall-clock timestamp of the most recent `willResignActive` the implementation observed.
        var inactiveEnteredAt: Date?

        override init() {
            super.init()
            foregroundObserver = NotificationCenter.default.addObserver(
                forName: UIApplication.didBecomeActiveNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                self?.inactiveEnteredAt = nil
                self?.applyDeferredRenderIfNeeded()
            }
            resignActiveObserver = NotificationCenter.default.addObserver(
                forName: UIApplication.willResignActiveNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                self?.inactiveEnteredAt = Date()
            }
        }

        private func applyDeferredRenderIfNeeded() {
            guard UIApplication.shared.applicationState == .active else { return }
            guard let pending = pendingMarkdown, let replay = replayDeferredRender else { return }
            pendingMarkdown = nil
            replayDeferredRender = nil
            replay()
        }

        deinit {
            if let foregroundObserver {
                NotificationCenter.default.removeObserver(foregroundObserver)
            }
            if let resignActiveObserver {
                NotificationCenter.default.removeObserver(resignActiveObserver)
            }
        }
        var lastFontSize: CGFloat = FontSettings.shared.scaledMessage(16.5)
        var openURL: OpenURLAction?
        /// Cached sizeThatFits results keyed by integer width bucket.
        var cachedSizes: [Int: CGFloat] = [:]
        var cachedSizeMarkdownCount: Int = 0
        /// Last textContainer width at which `updateUIView` ran.
        var lastRenderedWidth: CGFloat = -1
        /// [WATCHDOG-DIAG] Counters for localizing 0x8BADF00D watchdog crash.
        var sizeThatFitsCallCount: Int = 0
        var sizeThatFitsCacheHitCount: Int = 0
        var sizeThatFitsTotalMs: Double = 0
        var streamRenderCount: Int = 0
        /// HangFix(2026-05-14) - streaming-aware approximate cache.
        var lastFullMeasureBindingLen: Int = 0
        var lastFullMeasureHeight: [Int: CGFloat] = [:]
        var lastFullMeasureAt: CFAbsoluteTime = 0
        var renderer = MarkdownNSRenderer(baseFontSize: FontSettings.shared.scaledMessage(16.5))

        /// [WordFade] The textView whose storage the fade animator mutates.
        weak var fadeTextView: SelectableMarkdownTextView?

        /// [WordFade] Drives word-by-word alpha fade-in for streamed tokens.
        lazy var fadeAnimator: TextFadeAnimator = TextFadeAnimator { [weak self] in
            self?.fadeTextView?.setNeedsDisplay()
        }

        /// Off-screen textView used by `sizeThatFits` to measure pending attributedText that hasn't been
        /// committed to the on-screen textView yet.
        lazy var measureTextView: UITextView = {
            let tv = SelectableMarkdownTextView()
            tv.isScrollEnabled = false
            tv.isEditable = false
            tv.isSelectable = false
            tv.textContainerInset = UIEdgeInsets(top: 4, left: 0, bottom: 4, right: 0)
            tv.textContainer.lineFragmentPadding = 0
            tv.backgroundColor = .clear
            return tv
        }()

        @available(iOS 17.0, *)
        func textView(_ textView: UITextView, primaryActionFor textItem: UITextItem, defaultAction: UIAction) -> UIAction? {
            if case .link(let url) = textItem.content {
                return UIAction { [weak self] _ in
                    if let openURL = self?.openURL {
                        openURL(url)
                    } else {
                        UIApplication.shared.open(url)
                    }
                }
            }
            if #available(iOS 19, *) {
            } else if case .textAttachment(let attachment) = textItem.content,
                      attachment is TableAttachment {
                return UIAction { _ in }
            }
            return defaultAction
        }

        @available(iOS 17.0, *)
        func textView(_ textView: UITextView, menuConfigurationFor textItem: UITextItem, defaultMenu: UIMenu) -> UITextItem.MenuConfiguration? {
            switch textItem.content {
            case .link(let url):
                let copyAction = UIAction(title: AppLocalized("Copy Link"), image: PsycheIcon.uiImage(for: "doc.on.doc", pointSize: 17)) { _ in
                    UIPasteboard.general.string = url.absoluteString
                }
                let openAction = UIAction(title: AppLocalized("Open in Safari"), image: PsycheIcon.navOpenBrowser.uiImage(pointSize: 17)) { _ in
                    UIApplication.shared.open(url)
                }
                let menu = UIMenu(children: [copyAction, openAction])
                return UITextItem.MenuConfiguration(preview: nil, menu: menu)
            case .textAttachment(let attachment):
                if #available(iOS 19, *) {
                } else if let tableAttach = attachment as? TableAttachment {
                    let copyTableAction = UIAction(
                        title: AppLocalized("Copy Table"),
                        image: PsycheIcon.uiImage(for: "tablecells", pointSize: 18)
                    ) { _ in
                        UIPasteboard.general.string = tableAttach.plainText()
                    }
                    return UITextItem.MenuConfiguration(preview: nil, menu: UIMenu(children: [copyTableAction]))
                }
                guard let imageAttach = attachment as? ImageAttachment,
                      let image = imageAttach.loadedImage else {
                    return UITextItem.MenuConfiguration(preview: nil, menu: UIMenu(children: []))
                }
                let source = ImageExport.Source.markdown(imageAttach.source)
                let copyAction = UIAction(title: AppLocalized("Copy Image"), image: PsycheIcon.uiImage(for: "doc.on.doc", pointSize: 17)) { _ in
                    Task { await ImageExport.copy(source: source, displayed: image) }
                }
                let saveAction = UIAction(title: AppLocalized("Save to Camera Roll"), image: PsycheIcon.uiImage(for: "square.and.arrow.down", pointSize: 17)) { _ in
                    ImageExport.saveToPhotos(source: source, displayed: image) { _ in }
                }
                let menu = UIMenu(children: [copyAction, saveAction])
                return UITextItem.MenuConfiguration(preview: nil, menu: menu)
            @unknown default:
                return nil
            }
        }

        func textViewDidChangeSelection(_ textView: UITextView) {
            (textView as? SelectableMarkdownTextView)?.updateSelectionState()
        }

        func textView(_ textView: UITextView, shouldInteractWith URL: URL, in characterRange: NSRange, interaction: UITextItemInteraction) -> Bool {
            if interaction == .presentActions {
                let alert = UIAlertController(title: URL.absoluteString, message: nil, preferredStyle: .actionSheet)
                alert.addAction(UIAlertAction(title: AppLocalized("Copy Link"), style: .default) { _ in
                    UIPasteboard.general.string = URL.absoluteString
                })
                alert.addAction(UIAlertAction(title: AppLocalized("Open in Safari"), style: .default) { _ in
                    UIApplication.shared.open(URL)
                })
                alert.addAction(UIAlertAction(title: AppLocalized("Cancel"), style: .cancel))
                if let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene,
                   let root = scene.windows.first?.rootViewController {
                    var presenter = root
                    while let presented = presenter.presentedViewController { presenter = presented }
                    if let popover = alert.popoverPresentationController {
                        popover.sourceView = textView
                        let glyphRange = textView.layoutManager.glyphRange(forCharacterRange: characterRange, actualCharacterRange: nil)
                        popover.sourceRect = textView.layoutManager.boundingRect(forGlyphRange: glyphRange, in: textView.textContainer)
                    }
                    presenter.present(alert, animated: true)
                }
                return false
            }
            if let openURL {
                openURL(URL)
            } else {
                UIApplication.shared.open(URL)
            }
            return false
        }
    }
}
