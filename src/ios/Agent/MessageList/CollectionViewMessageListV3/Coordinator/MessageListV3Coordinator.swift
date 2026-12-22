//
//  MessageListV3Coordinator.swift
//  Psyche
//

import SwiftUI
import UIKit
import Combine
import UniformTypeIdentifiers

// MARK: - V3 Coordinator

extension CollectionViewMessageListV3 {

    /// Scroll mode: the only two states V3 needs.
    enum ScrollMode {
        /// Content growth pins offset to bottom.
        case autoScrolling
        /// User is reading above the bottom.
        case userBrowsing
    }

    @objc(PsycheMessageListV3Coordinator)
    final class Coordinator: NSObject, UICollectionViewDelegate, UIScrollViewDelegate, UICollectionViewDataSourcePrefetching {
        var onRetryMessage: ((UUID) -> Void)?
        var onOpenSoulSettings: (() -> Void)?
        var onRetryLast: (() -> Void)?
        var onEdit: ((UUID) -> Void)?
        var onDeleteFrom: ((UUID) -> Void)?
        var onWithdraw: ((UUID) -> Void)?
        var onResume: (() -> Void)?
        var onStop: (() -> Void)?
        var onCompact: ((UUID) -> Void)?
        var onRevertCompact: (() -> Void)?
        var onForceSync: (() -> Void)?
        var onShareMessages: ((UUID) -> Void)?
        var maxContentWidth: CGFloat = 0
        var lastInputFocused: Bool = false

        #if DEBUG
        deinit {
            decelDisplayLink?.invalidate()
        }
        #endif

        var scrollMode: ScrollMode = .autoScrolling {
            didSet {
                viewController?.messageListLayout?.isAutoScrollPinning = (scrollMode == .autoScrolling)
                if let cv = viewController?.collectionView {
                    lastDidScrollOffsetY = cv.contentOffset.y
                }
                if scrollMode == .autoScrolling, oldValue != .autoScrolling, toolFoldDeferred {
                    DispatchQueue.main.async { [weak self] in
                        self?.resnapshotIfToolFoldsChanged(caller: "toolFold-backToBottom")
                    }
                }
            }
        }
        /// True during settleAfterInteraction flush - suppresses contentSize KVO offset changes.
        var isFlushing = false
        /// True while an animated setContentOffset is in flight.
        var isAnimatingScrollToBottom = false

        var messageIndex: [UUID: Int] = [:]
        var itemToIndex: [MessageListItem: Int] = [:]

        var previousSnapshotIds: [MessageListItem] = []

        /// Per-message block count as of the last applied snapshot, used to detect the 0 -> >=1 edge that
        /// collapses the footer.
        var lastBlockCountByMessage: [UUID: Int] = [:]

        /// Footer shape as of the previous `updateBridge` call, per message.
        var lastFooterShapeByMessage: [UUID: FooterHeightShape] = [:]
        var snapshotMessages: [ChatMessage] = []

        var cellBridges: [UUID: CellStateBridgeV2] = [:]

        /// Caches measureAttributedStringHeight results by CONTENT, in an LRU that survives session change.
        var attrStringHeightCache = HeightLRU(capacity: 300)

        /// Per-applySnapshot instrumentation for the height cache.
        var heightCacheHits = 0
        var heightCacheMisses = 0
        var heightMeasureSeconds: CFAbsoluteTime = 0
        let heightCacheLogger = AppLogger(category: "HeightCache")
        /// Caches accurate user-bubble heights keyed by "content|width|fontsize" (user text has no
        /// cachedAttributedString identity to key on).
        var userBubbleHeightCache: [String: CGFloat] = [:]

        /// Memo for `liveAssistantIds(in:isProcessing:)`.
        var liveIdsMemo: (key: String, ids: Set<UUID>)?

        /// Bumped whenever block content/status changes in a way that can flip which messages are live, so
        /// `liveIdsMemo` recomputes.
        var streamGeneration: Int = 0

        var thinkingToggleSub: AnyCancellable?

        /// The runs folded in the last applied snapshot, per message.
        var toolFoldRunsByMessage: [UUID: [ToolFoldRun]] = [:]
        /// Same runs, by first block id - what a `.toolGroup` item carries.
        var toolFoldRunByFirstBlock: [UUID: ToolFoldRun] = [:]
        /// Keys of the runs the user opened.
        var expandedToolGroups: Set<String> = []
        /// Keys of runs that have been shown folded at least once.
        var presentedToolGroupKeys: Set<String> = []
        /// `.toolGroup` rows whose run changed in the latest plan while keeping their identity; reconfigured on
        /// the next apply.
        var changedToolGroupItems: [MessageListItem] = []
        /// True when the last plan held back a run (see `planToolFolds`), so the next return to the bottom /
        /// end of the turn re-plans.
        var toolFoldDeferred = false
        /// The session the two sets above belong to.
        var toolFoldSessionId: String?
        var toolGroupToggleSub: AnyCancellable?

        var attachMountSub: AnyCancellable?

        var botHandoffToggleSub: AnyCancellable?

        var attachmentSizeChangedSub: AnyCancellable?
        /// `.psycheAttachmentSizeChanged` bursts (a six-image message fires up to 12: header probe + decode
        /// completion per image).
        var attachmentSizeRefreshScheduled = false
        var pendingAttachmentSizeUrls: [String] = []

        /// Total character count of the last assistant message's blocks when the app entered background.
        var contentLengthAtBackground: Int?

        var lastMessageId: UUID?
        var lastMessageSub: AnyCancellable?
        var lastMessageBlockCountSub: AnyCancellable?

        /// Last observed value of the vm's `streamingUIUpdatesSuspended`, tracked so the vm-state subscription
        /// can detect a true→false transition and flush a snapshot deferred during the suspend window (see
        /// `suspendResumeSub`).
        var lastSuspendedValue: Bool = false
        /// Watches the vm for the moment `streamingUIUpdatesSuspended` clears, then flushes the pending
        /// snapshot.
        var suspendResumeSub: AnyCancellable?

        /// Adaptive streaming throttle: last time flushStreamingLayout actually ran.
        var lastStreamingLayoutTime: Date = .distantPast
        /// Trailing-edge work item so the final streaming update is not lost.
        var pendingStreamingLayout: DispatchWorkItem?


        /// Scroll coalescing: batches rapid scroll signals into one 80ms action.
        var pendingScrollWork: DispatchWorkItem?

        /// When true, contentSize KVO keeps pinning to bottom until layout stabilizes.
        var clampAfterSessionLoad: Bool = false
        /// Hard deadline to stop clamping (2s after session load).
        var clampDeadline: Date = .distantPast

        let sheetPresenter = ToolSheetPresenter()
        let compactSummaryPresenter = CompactSummaryPresenter()
        var sheetOverlayHost: UIHostingController<SheetOverlayView>?

        weak var viewController: MessageListViewController?
        weak var vm: AIChatViewModel?
        var dataSource: UICollectionViewDiffableDataSource<Section, MessageListItem>!
        var subscriptions = Set<AnyCancellable>()
        var contentSizeObservation: NSKeyValueObservation?

        // MARK: Stored state of +CellConfiguration  [split seam]

        let screenshotLogger = AppLogger(category: "TurnScreenshot")
        /// Verbose stage-by-stage trace of captureScrollingTurnScreenshot used to chase the "top blank when
        /// long-press from middle/bottom" symptom that the first repair (5e3c6160) didn't fully eliminate.
        let chatScreenshotLogger = AppLogger(category: "ChatScreenshot")
        /// Counts cells configured since last applySnapshot to detect first-cell timing.
        var cellConfigCount: Int = 0
        var firstCellConfigTime: CFAbsoluteTime = 0

        /// Subscriptions for bridge detailBlock → sheet presenter forwarding.
        var bridgeSheetSubs: [UUID: AnyCancellable] = [:]

        // MARK: Stored state of +Snapshot  [split seam]

        /// When a snapshot is deferred (e.g. streaming UI updates suspended), set to true so the implementation
        /// know to re-apply later.
        var hasPendingSnapshot: Bool = false

        // MARK: Stored state of +HeightEstimation  [split seam]

        /// Content-hash key of a row for the cross-load height memo, or nil for rows it does not cover.
        var stableHeightKeyCache: [MessageListItem: (signature: Int, key: String)] = [:]

        // MARK: Stored state of +Scroll  [split seam]

        let nearBottomThreshold: CGFloat = 20

        /// Tighter threshold for *re-acquiring* `.autoScrolling` after a deliberate user interaction settles.
        let reacquireAutoScrollThreshold: CGFloat = 4

        /// How far the offset must move UP in one callback before it counts as the user scrolling away from the
        /// bottom.
        let indirectScrollExitThreshold: CGFloat = 10

        /// Previous `scrollViewDidScroll` offset, for the comparison above.
        var lastDidScrollOffsetY: CGFloat = 0

        /// The user-message id the up-button last jumped to, so a repeated tap walks one turn further back.
        var lastJumpedUserId: UUID?

        /// See `CollectionViewMessageListV3.extraTopInset`.
        var extraTopInset: CGFloat = 0

        /// Base contentInset.bottom = inputBarHeight + floatingBarHeight + 8.
        var baseBottomInset: CGFloat = 0

        // MARK: Stored state of the composer-shrink absorption  [T-send-composer-shrink-absorb]
        /// See `ComposerShrinkAbsorption`. `baseBottomInset` already has `composerShrink.absorbed` taken out of
        /// it.
        var composerShrink = ComposerShrinkAbsorption()
        /// The composer's height as layout last reported it (not debounced). nil for lists with no composer
        /// (the sub agent transcript).
        var composerLiveHeight: ComposerLiveHeight?
        var composerBlurHeightOffset: CGFloat?
        /// Absorption only runs for a short while after the user sent a message (or asked to follow the
        /// bottom): that is when the composer shrinks AND rows are appended.
        var composerShrinkAbsorbDeadline: CFAbsoluteTime = 0

        // MARK: Stored state of +Search  [split seam]
        var searchHidesComposer = false
        var searchActiveSub: AnyCancellable?

        // MARK: Stored state of +DecelDisplayLink  [split seam]

        #if DEBUG
        var decelDisplayLink: CADisplayLink?
        var decelDLLastTimestamp: CFTimeInterval = 0
        var decelDLFrames: Int = 0
        var decelDLDrops: Int = 0
        var decelDLMinGapMs: Double = .infinity
        var decelDLMaxGapMs: Double = 0
        var decelDLExpectedMs: Double = 16.67

        #endif

        // MARK: Stored state of +ScrollViewDelegate  [split seam]

        /// Track last logged offset to detect jumps after settle.
        var lastLoggedOffset: CGFloat = 0
        var settleJustFinished = false

        var scrollSamples = 0
        var lastScrollFlushOffset: CGFloat = 0
        var lastScrollFlush: CFTimeInterval = 0

        var decelStartTime: CFTimeInterval = 0
        var decelStartOffset: CGFloat = 0
        var decelTargetOffset: CGFloat = 0
        var decelLastFrameTime: CFTimeInterval = 0
        var decelFrameCount = 0
        var decelSlowFrameCount = 0
        /// A frame gap above this (seconds) during deceleration is a dropped frame worth logging.
        let decelSlowFrameThreshold: CFTimeInterval = 0.032

    }
}
