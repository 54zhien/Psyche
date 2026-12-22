//
//  AIChatView.swift
//  Psyche - chat page (AIChatView)
//
//  AIChatView - the chat page: message list, composer, navigation bar, banners,
//  sheets and full-screen previews for one session (or a draft / a remote
//  device's read-only session).
//
//  Map of the AIChatView files
//  ===========================
//
//    AIChatView/AIChatView.swift            this file: CachedViewModel (the
//        @StateObject that resolves the cached AIChatViewModel), AIChatView's
//        stored state (@State, @StateObject, @AppStorage, ...), init, and `body`
//        (the type-erased page content plus its sheet / alert / onChange /
//        onReceive chain)
//    AIChatView/AIChatView+<Concern>.swift  AIChatView members by concern:
//        QuickActions       home-screen Quick Actions (camera, workflow handoff)
//        ShareInjection     share-extension items and Move-to transfers dropped
//                           into the composer; Provider-export JSON detection
//        TrailingMenu       the "..." menu, share picker, New Chat from the
//                           menu, Force Sync / Force Pull
//        NavigationTitle    principal toolbar content: title, model selector,
//                           speed tier / fast mode gates, thinking badge, and
//                           the session title snapshot
//        Banners            kernel boot overlay, top banners (scheduled task,
//                           error, notice), error card, DEBUG fork banner
//        MessagesArea       message list container, scroll buttons, floating
//                           tool preview, content width
//        LinkAndDrop        markdown image taps -> gallery, psyche:// and web
//                           link routing, full-screen cover reset, drag & drop
//        ComposerControls   composer buttons and rows: attachments "+", slash,
//                           read-aloud, language, mic, send, field / waveform,
//                           iPad resize handle
//        InputBar           keyboard handlers (ComposerActionChannel) and the
//                           `inputBar` view with its height bookkeeping
//        InputPopups        slash-command and @-mention popups, their rows and
//                           chrome, attachment grid
//        Send               canSend / canEnqueue, voice-then-send, enqueue, send
//    AIChatView/Composer/   types the composer is built from: surfaces / glow,
//        send button, mic button, action channels, voice correction context
//    AIChatView/Toolbar/    navigation bar modifiers, the equatable-gated
//        toolbar host and "..." menu, SpeedTier display strings
//    AIChatView/Sheets/     provider import prompt, Move to Session, speech
//        language, compact summary, token usage
//    AIChatView/Overlays/   Face ID lock gate, empty-chat directory timeline,
//        session loading card
//    AIChatView/Support/    ChatColors, SystemResourceMonitor, sheet item
//        targets, ViewWillDisappearHook, UIView helper
//
//  Rules that keep this split working
//  ==================================
//
//  - Stored properties (@State, @StateObject, @ObservedObject, @AppStorage,
//    @Environment, ...) stay in this file's struct body: Swift extensions cannot
//    hold them. New state goes here too.
//  - `body` stays one expression in this file. It is type-erased with AnyView
//    before its modifier chain on purpose (see [T-ios-chat-body-stack-erase]);
//    move new sub-views into an AIChatView+<Concern> file as computed
//    properties instead of growing it.
//  - Declarations used from another file are module-internal (they were
//    `private` while AIChatView was one file); treat them as private to the
//    chat page. Types used by a single file stay `private` there.
//  - `psycheLogger` is file-private, one copy per file that logs, matching the
//    rest of the app (AppLogger only holds its category, so copies are equal).
//  - Source-scanning tests (PsycheTests/Standalone) read every file under
//    Views/Chat/AIChatView/, so code may move between these files freely.
//
//  History: until the split all of this was Views/Chat/AIChatView.swift (~7.7k
//  lines). The code was moved verbatim; the differences are the repeated import
//  list, the per-file logger copies, the dropped `private` / `fileprivate` and
//  the `extension AIChatView { }` wrappers.
//

import AVFoundation
import AVKit
import Combine
import GameController
import QuickLook
import QuickLook
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import WebKit

private let psycheLogger = AppLogger(category: "PsycheURL")

/// Wrapper that resolves an AIChatViewModel from the cache.
@MainActor
final class CachedViewModel: ObservableObject {
    let vm: AIChatViewModel
    /// True if this ViewModel was freshly created (not found in cache).
    let isNew: Bool
    /// Forwards the VM's objectWillChange to this wrapper so SwiftUI observes all @Published changes
    /// through the @StateObject.
    private var cancellable: AnyCancellable?

    init(sessionId: String?, initialGroupId: String? = nil) {
        if let sessionId {
            let (cached, isNew) = ViewModelCache.shared.getOrCreate(for: sessionId)
            self.vm = cached
            self.isNew = isNew
            if !isNew, ViewModelCache.shared.consumeStaleFlag(sessionId: sessionId) {
                psycheLogger.info("🔑DRAFT CachedViewModel.init sessionId=\(sessionId) — STALE flag consumed, scheduling reload")
                Task { @MainActor [weak vm = cached] in
                    await vm?.loadSession()
                }
            }
            psycheLogger.info("🔑DRAFT CachedViewModel.init sessionId=\(sessionId) vm=\(cached.vmInstanceId) isNew=\(isNew)")
        } else if let parked = ViewModelCache.shared.takeParkedNewChat(groupId: initialGroupId) {
            self.vm = parked
            self.isNew = true
            psycheLogger.info("🔑DRAFT CachedViewModel.init DRAFT resumed parked vm=\(parked.vmInstanceId)")
        } else {
            let draft = ViewModelCache.shared.createDraft()
            self.vm = draft
            self.isNew = true
            psycheLogger.info("🔑DRAFT CachedViewModel.init DRAFT vm=\(draft.vmInstanceId)")
        }
        cancellable = vm.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }

        if !isNew {
            DispatchQueue.main.async { [weak self] in
                self?.objectWillChange.send()
            }
        }
    }
}

// MARK: - Main View

struct AIChatView: View {
    var sessionId: String? = nil
    /// The draft ID from the parent (e.g. "__new__<UUID>") for notification correlation.
    var draftId: String? = nil
    /// If non-nil, this is a read-only view of a remote device's session.
    var remoteDeviceId: String? = nil
    /// Model group to bind when creating a new session (from long-press FAB).
    var initialGroupId: String? = nil
    @EnvironmentObject var shareCoordinator: ShareCoordinator
    @StateObject var cached: CachedViewModel
    /// Relay for the composer's key callbacks.
    @State var composerActions = ComposerActionChannel()
    /// Observed so that switching the Return mode from the send button's long-press menu re-renders the
    /// composer.
    @AppStorage("returnKeyBehavior") var returnKeyBehavior: Int = 0

    /// The actual ViewModel - always derived from the @StateObject to avoid the @ObservedObject
    /// re-init-on-body-recompute problem.
    var vm: AIChatViewModel { cached.vm }

    /// Whether this view is in read-only mode (remote session).
    var isReadOnly: Bool { remoteDeviceId != nil }

    /// Binding to vm.inputText, routed through the stable @StateObject.
    var inputTextBinding: Binding<String> {
        Binding(
            get: { cached.vm.inputText },
            set: { cached.vm.inputText = $0 }
        )
    }

    init(sessionId: String? = nil, draftId: String? = nil, remoteDeviceId: String? = nil, initialGroupId: String? = nil) {
        self.sessionId = sessionId
        self.draftId = draftId
        self.remoteDeviceId = remoteDeviceId
        self.initialGroupId = initialGroupId
        _cached = StateObject(wrappedValue: CachedViewModel(sessionId: sessionId, initialGroupId: initialGroupId))
        AIChatViewModel.onAppearTimestamp = CFAbsoluteTimeGetCurrent()
    }
    @StateObject private var oauth = ClaudeOAuthManager.shared
    @StateObject private var geminiOAuth = GeminiOAuthManager.shared
    @StateObject var speechManager = SpeechRecognitionManager.shared
    @ObservedObject private var mentionIndex = FileMentionIndex.shared
    @ObservedObject var configStore = ProviderConfigStore.shared
    @ObservedObject private var fontSettings = FontSettings.shared
    @ObservedObject private var deepLink = DeepLinkCoordinator.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceTransparency) var reduceTransparencyForComposerBlur
    @Environment(\.novaNewChatAction) var novaNewChatAction
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    /// Full-screen chat: the model pull-up sheet anchors to the physical display bottom so its
    /// display-concentric corners follow the screen.
    var composerPullUpSheetConfiguration: ComposerPullUpSheetConfiguration {
        ComposerPullUpSheetConfiguration()
    }
    @Environment(\.dynamicTypeSize) var chatDynamicTypeSize
    @State var inputFocused: Bool = false
    @State private var composerFocusLossRevision = 0
    /// The search bar is open (mirrors vm.chatSearch.isActive): it shows under the navigation bar and the
    /// composer is hidden.
    @State var isChatSearchActive = false
    /// True while the iPad keyboard is visible but not docked across the bottom of the screen (floating
    /// mini keyboard, split / undocked keyboard).
    @State private var keyboardUndocked: Bool = false
    @State var inputHasSelection: Bool = false
    @State var inputIsScrollable: Bool = false
    /// True when the composer's text is scrolled to its end (or is short enough not to scroll).
    @State var inputAtScrollBottom: Bool = true
    @State var inputBarHeight: CGFloat = 0
    @State var inputBarHeightDebounce: Task<Void, Never>?
    /// The most recent ON-SCREEN composer height reported by onGeometryChange.
    var latestInputBarFrameH: CGFloat { composerLiveHeight.value }
    /// The same measurement, handed to the message list the moment it is made (a reference box: writing it
    /// does not re-evaluate this body).
    @State var composerLiveHeight = ComposerLiveHeight()
    /// Liveness signal for the composer's geometry reporting: bumped on every onGeometryChange callback
    /// (including off-screen ones, which still prove the host is laying out), plus the wall clock of the
    /// last one.
    @State var inputBarGeometryTick: Int = 0
    @State var inputBarLastGeometryAt: CFAbsoluteTime?
    @State private var inputBarHealthProbe: Task<Void, Never>?
    /// False until the FIRST non-zero inputBarHeight lands.
    @State var didSeedInputBarHeight = false
    /// Swipe-up-to-send drag progress in 0...1.
    @State var sendSwipeProgress: CGFloat = 0
    /// Live finger location within the input-bar coordinate space while a swipe-up-to-send drag is in
    /// progress.
    @State var sendSwipeLocation: CGPoint = .zero
    /// Drag translation at the moment swipe-to-send took over from the composer's inner scroll, so send
    /// progress is measured from THERE rather than from the drag's origin.
    @State var sendSwipeAnchor: CGFloat?
    /// Vertical drag distance (points) above which a swipe-up release fires `performSend()`.
    static let kSendSwipeThreshold: CGFloat = 120
    /// Progress fraction (0...1) at which the release-to-send threshold engages: haptic tick fires, capsule
    /// is fully opaque, and lifting the finger sends.
    static let kSendSwipeArmFraction: CGFloat = 0.8

    /// Whether a vertical drag on the input bar belongs to swipe-to-send rather than the composer text's
    /// own inner scroll.
    var swipeToSendAllowed: Bool {
        !inputIsScrollable || inputAtScrollBottom
    }

    @State var helperSheetTarget: HelperSheetTarget?
    @State var agentCallbackDetail: AgentCallbackDetailTarget?
    @State var showFileBrowser = false
    @State var showDownloadsPanel = false
    @State private var locateDownloadTarget: DownloadLocateTarget?
    /// A tapped psyche:// link that names a folder.
    @State var browsePsycheFolder: PsycheFolderBrowseTarget?
    @State var showBrowserSheet = false
    @State var showTerminal = false
    @State private var terminalInitCommand: String?
    @StateObject var composerAttachmentPanel = ComposerAttachmentPanel()
    /// Mirrors ChatSendButton's full busy state (own loop, running sub agents, scheduled follow-up) so the
    /// composer keeps the send/stop ellipse visible while the conversation is busy even with an empty
    /// input.
    @State var composerExternalSendBusy = false
    @State private var isDropTargeted = false
    @State var showCamera = false
    @State var showPhotoPicker = false
    @State var showDocumentPicker = false
    @State var showMoveToSheet = false
    @State var showClearChatConfirm = false
    /// Confirmation gate for "New Chat" from the "…" menu while the current session is still streaming:
    /// stopping the task is destructive enough to warrant an explicit confirm.
    @State var showNewChatStopConfirm = false
    @State var showForcePullConfirm = false
    @ObservedObject private var voiceMode = VoiceModePreference.shared
    var voiceInputActive: Bool {
        get { voiceMode.isVoiceActive }
        nonmutating set { voiceMode.isVoiceActive = newValue }
    }
    @StateObject var voiceVM = VoiceInputViewModel()
    /// Global read-replies state - observed so the voice-mode "Read replies" toggle reflects enabled/muted
    /// in lockstep with the global voice-output capsule.
    @ObservedObject var voiceOutput = VoiceOutputState.shared
    @AppStorage("cloudSync.v2.enabled") var iCloudSyncEnabled: Bool = false
    /// Codex Fast Mode toggle ("..." menu, OpenAI OAuth only).
    @AppStorage(OpenAIProvider.fastModeDefaultsKey) var codexFastModeEnabled: Bool = false
    /// The tier key.
    @AppStorage(SpeedTierSettings.tierDefaultsKey) var speedTierRaw: String = ""
    /// Mirrors AlwaysOnController.visibleEffective for the … menu.
    @State var keepAwakeThisChat = false
    /// "Use Screen Saver" row checked.
    @State var screenSaverNowThisChat = false
    @AppStorage("appLanguage") private var observedAppLanguage: String = ""
    @State var isForcePulling = false
    @State var forcePullToast: String?
    @State var compactConfirmMessageId: UUID?
    /// True while unsent share-extension content is in the input bar.
    @State var hasInjectedShareContent = false
    @State var showThinkingLevelSheet = false
    @State var showSessionSkills = false
    @State var showSessionMCPs = false
    @State var showSessionMemory = false
    @State var showEnhancedCacheAlert = false
    @State var showTokenUsage = false
    @State var pendingProviderImport: PendingProviderImport?
    @State private var providerImportResult: String?
    /// The open share picker (long-press "Share…" or "…" → Share…).
    @State var shareRequest: ChatShareRequest?
    @State var attachmentGridHeight: CGFloat = 0
    @State var transcriptHeight: CGFloat = 0
    /// Tracks how much of recognizedText has already been appended to inputText.
    @State var lastRecognizedLength: Int = 0
    /// Intent-based auto-scroll: stays true until the user actively scrolls up.
    @State private var topSafeAreaInset: CGFloat = 59
    /// Measured height of everything in `topBanners` together - what the list must start below.
    @State var topBannersHeight: CGFloat = 0
    @Environment(\.horizontalSizeClass) var hSizeClass

    /// Measured width of the composer's bottom row, used to decide whether the read-aloud toggle can afford
    /// its text label.
    @State var inputBottomRowWidth: CGFloat = 0
    @Environment(\.scenePhase) private var scenePhase

    // MARK: - [T-ipad-composer-resize] Draggable composer height (iPad only)

    /// Persisted composer height as a FRACTION of screen height.
    @AppStorage("chat.composer.heightFraction") var composerHeightFraction: Double = 0
    /// Live delta while a drag is in flight, in POINTS.
    @State var composerDragOffset: CGFloat = 0
    /// Top edge (screen Y) of the software keyboard while it is up; nil when hidden / floating offscreen.
    @State var composerKeyboardTopY: CGFloat? = nil

    /// The drag handle is iPad-only: on iPhone the composer is already close to the keyboard and a
    /// 50%-height composer would leave no readable transcript, so the affordance is not offered there.
    var composerResizeEnabled: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    /// Upper bound for the composer: half the screen.
    var composerMaxHeight: CGFloat { UIScreen.main.bounds.height * 0.5 }

    /// The resolved text-view height, or nil to let the composer size itself.
    var composerTextHeight: CGFloat? {
        guard composerResizeEnabled else { return nil }
        let base = composerHeightFraction > 0
            ? UIScreen.main.bounds.height * composerHeightFraction
            : 0
        guard base > 0 || composerDragOffset != 0 else { return nil }
        let start = base > 0 ? base : Self.composerDefaultHeight
        return min(max(start + composerDragOffset, Self.composerDefaultHeight), composerMaxHeight)
    }

    /// Maximum height of the text view before it scrolls internally, following the reference
    /// implementation's editing composer.
    var composerMaxTextHeight: CGFloat {
        let screenHeight = UIScreen.main.bounds.height
        let available: CGFloat
        if let top = composerKeyboardTopY, top > 0, top < screenHeight {
            available = top
        } else {
            available = screenHeight > 0 ? screenHeight : 800
        }
        let capsuleCap = min(
            max(0, available - PsycheComposerGeometry.raisedBottomSpacing),
            max(PsycheComposerGeometry.baseHeight,
                available * PsycheComposerGeometry.editingMaxHeightFraction)
        )
        return max(44, capsuleCap
            - PsycheComposerGeometry.textTopInset
            - PsycheComposerGeometry.textBottomInset)
    }

    /// Character count of the last assistant message (0 when the transcript ends with a user message or is
    /// empty).
    var lastAssistantContentLength: Int {
        guard let last = vm.messages.last, last.role == .assistant else { return 0 }
        return last.blocks.reduce(0) { $0 + $1.content.count }
    }

    /// The composer's natural cap when it has never been resized.
    static var composerDefaultHeight: CGFloat { PastableUITextView.defaultMaxHeight }
    /// Face ID lock state - observed so the navbar title can blur in lockstep with the chat-body
    /// SessionLockGateOverlay (both read `lockStore.isVisuallyLocked(sid)` rather than recomputing the
    /// 4-guard expression.
    @ObservedObject var lockStore = SessionLockStore.shared
    /// Opacity for the fallback capsule highlight (animated 3× pulse on model switch).
    @State var fallbackPulseOpacity: Double = 0

    /// Snapshot of the current session's title + category, refreshed when the session updates (e.g.
    /// auto-generated title arrives).
    @State var titlePillSession: ChatSession?
    /// Session being edited via the title-pill tap.
    @State var titlePillEditSession: ChatSession?
    /// Default chat title for sessions without a generated title.
    @State var soulName: String = SoulStore.cachedMetadata.name.isEmpty
        ? "Psyche" : SoulStore.cachedMetadata.name

    /// True when any sheet or fullScreenCover is presented (suppress auto-focus to avoid keyboard bugs).
    var hasOverlayPresented: Bool {
        showFileBrowser || showBrowserSheet || showTerminal || showCamera
            || showPhotoPicker || showDocumentPicker
    }

    /// Tracks whether this ChatView is the currently visible screen.
    @State var isChatViewVisible: Bool = false
    /// Set when the page commits to leaving; gates the delayed composer focus timers.
    @State var pageLeaveLatch = PageLeaveLatch()


    @State var previewImageFile: URL?
    @State var imageGallery: GalleryPresentation?
    @State var previewVideoFile: URL?
    @State var previewAudioFile: URL?
    @State var previewTextFile: URL?
    @State var previewMarkdownFile: URL?
    @State var previewHTMLFile: URL?
    @State var previewDocumentFile: URL?
    @State var shareFile: URL?
    @State var safariURL: URL?
    @State var fullBrowserURL: URL?
    @State private var fullBrowserIsLocal = false
    /// Filename to show in the "file missing" alert.
    @State var missingPsycheFileName: String?

    /// onAppear body extracted out of `body`: with the inline `.toolbar` the ~80-modifier chain plus its
    /// closures exceeded the Swift type checker's time budget.
    private func handleViewAppear() {
        wireComposerActions()
        ViewModelCache.shared.unparkNewChat(vm)
        AlwaysOnController.shared.chatAppeared(key: vm.sessionId ?? vm.draftId)
        let sinceInit = (CFAbsoluteTimeGetCurrent() - AIChatViewModel.onAppearTimestamp) * 1000
        psycheLogger.info("[SessionLoad] onAppear T+\(String(format: "%.0f", sinceInit))ms isNew=\(cached.isNew) msgs=\(vm.messages.count)")
        didSeedInputBarHeight = false
        inputBarHeightDebounce?.cancel()
        inputBarHeightDebounce = nil
        AppLogger(category: "InputBarLayout").info("inputBarHeight re-arm seed on appear (was \(inputBarHeight))")
        vm.sessionId = sessionId
        vm.draftId = draftId
        vm.remoteDeviceId = remoteDeviceId
        vm.initialGroupId = initialGroupId
        if let sessionId { AIChatViewModel.activeSessionId = sessionId }
        vm.ensureKernelBooted()
        if let sessionId {
            if cached.isNew || (vm.messages.isEmpty && !vm.isLoadingSession) {
                // Load session if: (a) VM is freshly created, or (b) cache hit but messages
                // are empty — this can happen on iOS 16 where NavigationStack may recreate
                // @StateObject unexpectedly, causing isNew=false but an empty VM.
                psycheLogger.info("🔄SESSION AIChatView.onAppear loading session \(sessionId) isNew=\(cached.isNew) msgs=\(vm.messages.count)")
                Task(priority: .userInitiated) {
                    _ = await ChatStore.shared.repairSessionIfNeeded(sessionId: sessionId)
                    await vm.loadSession()
                }
            } else if vm.messages.isEmpty && vm.isLoadingSession {
                psycheLogger.info("🔄SESSION AIChatView.onAppear WAITING for in-flight load session=\(sessionId)")
                Task {
                    for _ in 0..<20 {
                        try? await Task.sleep(nanoseconds: 100_000_000)
                        if !vm.isLoadingSession { break }
                    }
                    if vm.messages.isEmpty && !vm.isLoadingSession {
                        psycheLogger.warning("🔄SESSION AIChatView.onAppear RETRY load — messages still empty after in-flight load for \(sessionId)")
                        await vm.loadSession()
                    }
                }
            } else {
                let reuseStart = CFAbsoluteTimeGetCurrent()
                psycheLogger.info("🔄SESSION AIChatView.onAppear REUSING cached vm for \(sessionId) isProcessing=\(vm.isProcessing) msgs=\(vm.messages.count)")
                vm.mountPsyche(for: sessionId)
                if !vm.isProcessing && !vm.isCompacting {
                    Task { @MainActor in await vm.reloadMessagesFromDB(reason: "AIChatView.onAppear-reuse") }
                }
                vm.consumeDeferredSnapshotIfNeeded()
                let mountElapsed = (CFAbsoluteTimeGetCurrent() - reuseStart) * 1000
                if !vm.messages.isEmpty {
                    vm.forceScrollToBottom.send()
                }
                let totalElapsed = (CFAbsoluteTimeGetCurrent() - reuseStart) * 1000
                psycheLogger.info("[SessionLoad] \(sessionId) — REUSE: \(String(format: "%.1f", totalElapsed))ms [mount: \(String(format: "%.1f", mountElapsed)) | msgs: \(vm.messages.count)]")
            }
        } else {
            psycheLogger.info("🔄SESSION AIChatView.onAppear nil sessionId — draft mode")
            let focusRevision = composerFocusLossRevision
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                guard composerFocusLossRevision == focusRevision,
                      !hasOverlayPresented, canRunDelayedComposerFocus("draft") else { return }
                inputFocused = true
            }
        }
        psycheLogger.info("[Share] AIChatView.onAppear: sessionId=\(sessionId ?? "nil") bufferVersion=\(shareCoordinator.bufferVersion) hasBuffer=\(shareCoordinator.pendingShareBuffer != nil)")
        injectPendingShareIfNeeded()
        injectPendingTransferIfNeeded()
        isChatViewVisible = true
        pageLeaveLatch.markAppeared()
        let crumbChat = "chat:" + CrashBreadcrumbs.hash8(vm.sessionId ?? vm.draftId ?? "draft")
        CrashBreadcrumbs.record("page.show", detail: crumbChat)
        CrashBreadcrumbs.setSlot("page", value: crumbChat)
        refreshTitlePillSession()
        tryMarkWorkflowChatReady(reason: "onAppear")
    }

    /// End-of-turn auto-focus body extracted out of `body`'s `.onChange(of: vm.isProcessing)` closure.
    private func handleProcessingChange(_ processing: Bool) {
        if !processing {
            let autoFocusEnabled = (UserDefaults.standard.object(forKey: "chat.autoFocusAfterReply") as? Bool) ?? true
            guard autoFocusEnabled else { return }
            let wasRetry = vm.turnStartedByRetry
            vm.turnStartedByRetry = false
            guard !wasRetry else { return }
            let wasSilent = vm.turnWasSilentProgrammatic
            vm.turnWasSilentProgrammatic = false
            guard !wasSilent else { return }
            if GCKeyboard.coalesced != nil {
                AppLogger(category: "ContextUsageHint").info("[AutoFocus] immediate (hardware keyboard) → inputFocused=true")
                inputFocused = true
            } else {
                guard !inputFocused else { return }
                let focusRevision = composerFocusLossRevision
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                    guard composerFocusLossRevision == focusRevision,
                          !hasOverlayPresented, canRunDelayedComposerFocus("after-reply") else { return }
                    guard !vm.isProcessing, vm.promptQueue.isEmpty else { return }
                    guard !vm.turnStartedByRetry else { return }
                    guard !vm.isProcessing, !vm.turnWasSilentProgrammatic else { return }
                    let lastAssistantLength = lastAssistantContentLength
                    if lastAssistantLength < 600 {
                        AppLogger(category: "ContextUsageHint").info("[AutoFocus] +1.5s → inputFocused=true (lastAssistantLength=\(lastAssistantLength))")
                        inputFocused = true
                    }
                }
            }
        }
    }

    private var bodyBase: AnyView {
        AnyView(ZStack {
            chatMessagesWithBottomBar
                .simultaneousGesture(
                    TapGesture().onEnded {
                        if vm.speakEnabled && vm.speechPlayerExpanded {
                            withAnimation(.easeInOut(duration: 0.16)) {
                                vm.speechPlayerExpanded = false
                            }
                        }
                    }
                )
                .overlay(alignment: .bottomTrailing) {
                    floatingSpeechButton
                }
                .overlay {
                    ZStack {
                        let enteringUnloaded = sessionId != nil
                            && vm.messages.isEmpty
                            && !vm.hasCompletedInitialLoad
                        if (vm.isLoadingSession || enteringUnloaded) && vm.messages.isEmpty {
                            SessionLoadingCard()
                                .transition(.opacity.combined(with: .scale(scale: 0.92)))
                                .accessibilityIdentifier("sessionLoadingCard")
                        }
                    }
                    .animation(.easeOut(duration: 0.28), value: vm.isLoadingSession)
                    .allowsHitTesting(false)
                }
                .overlay {
                    SessionLockGateOverlay(sessionId: vm.sessionId)
                }
                .onChange(of: vm.isLoadingSession) { newValue in
                    psycheLogger.warning("[SpinnerTrace] isLoadingSession → \(newValue) sid=\(vm.sessionId?.prefix(8) ?? "nil") msgs=\(vm.messages.count)")
                }

            kernelBootOverlay
        })
    }

    private var bodyChunkA: AnyView {
        AnyView(
            bodyBase
        .background(ChatColors.background)
        .onDrop(of: [.image, .movie, .fileURL, .data], isTargeted: $isDropTargeted) { providers in
            handleDropProviders(providers)
            return true
        }
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: 16)
                    .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [8]))
                    .background(Color.accentColor.opacity(0.08).clipShape(RoundedRectangle(cornerRadius: 16)))
                    .padding(8)
                    .allowsHitTesting(false)
            }
        }
        .environment(\.chatSessionId, vm.sessionId)
        .modifier(NavBarStyleModifier(topSafeAreaInset: $topSafeAreaInset))
        .safeAreaInset(edge: .top, spacing: 0) {
            topBanners
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                    if abs(height - topBannersHeight) > 0.5 { topBannersHeight = height }
                }
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { chatInlineToolbar }
        .sheet(item: $titlePillEditSession) { session in
            SessionEditSheet(session: session) { newTitle, newCategory in
                Task {
                    await ChatStore.shared.updateSessionTitle(session.id, title: newTitle, category: newCategory)
                    refreshTitlePillSession()
                }
                titlePillEditSession = nil
            }
        }
        .alert(AppLocalized("Force Pull Messages"), isPresented: $showForcePullConfirm) {
            Button(AppLocalized("Pull from iCloud"), role: .destructive) {
                runForcePull()
            }
            Button(AppLocalized("Cancel"), role: .cancel) {}
        } message: {
            Text(AppLocalized("This will delete all local messages for this chat and re-download them from iCloud. Local changes that haven't synced yet will be lost. Continue?"))
        }
        .modifier(ProviderImportPromptModifier(
            pending: $pendingProviderImport,
            result: $providerImportResult,
            onImport: { json in configStore.importInstanceJSON(json) },
            onAttach: { url in vm.addFileAttachment(from: url) }
        ))
        .overlay(alignment: .top) {
            if let msg = forcePullToast {
                Text(msg)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(Color.accentColor, in: Capsule())
                    .padding(.top, 8)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.3), value: forcePullToast)
        )
    }

    private var bodyChunkB: AnyView {
        AnyView(
            bodyChunkA
        .sheet(isPresented: $showDownloadsPanel) {
            BrowserDownloadPanelSheet(sessionId: vm.sessionId ?? "") { filename in
                showDownloadsPanel = false
                locateDownloadTarget = DownloadLocateTarget(filename: filename)
            }
        }
        .sheet(item: $browsePsycheFolder) { target in
            NavigationStack {
                FileBrowserView(rootPath: target.root, initialPath: target.folder, rootLabel: target.label)
            }
        }
        .sheet(item: $locateDownloadTarget) { target in
            if let sid = vm.sessionId {
                NavigationStack {
                    FileBrowserView(
                        rootPath: AIChatViewModel.psycheWorkspacePersistentDir(for: sid),
                        rootLabel: "/var/psyche/workspace",
                        highlightFileName: target.filename
                    )
                }
            }
        }
        .alert("Enhanced Cache", isPresented: $showEnhancedCacheAlert) {
            Button("Enable") {
                UserDefaults.standard.set(true, forKey: "enhancedCacheConfirmed")
                cached.vm.enhancedCacheEnabled = true
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Enhanced cache extends the cache TTL from 5 minutes to 1 hour. Cache writes cost more (2x vs 1.25x base price), but cache reads remain cheap (0.1x). Recommended for long coding sessions where request gaps may exceed 5 minutes.")
        }
        .alert(AppLocalized("Context Near Capacity"), isPresented: Binding(get: { vm.showCompactBeforeSendPrompt }, set: { vm.showCompactBeforeSendPrompt = $0 })) {
            Button(AppLocalized("Compact & Send")) {
                vm.compactAndSend()
            }
            Button(AppLocalized("Compact & Enable Auto-Compact")) {
                vm.autoCompactEnabled = true
                vm.compactAndSend()
            }
            Button(AppLocalized("Cancel"), role: .cancel) {
                vm.cancelCompactBeforeSend()
            }
        } message: {
            Text(AppLocalized("Conversation context is nearly full. Compact the history to free up space before sending. Enabling auto-compact will do this automatically from now on."))
        }
        .alert(AppLocalized("Context Full"), isPresented: Binding(get: { vm.showContextExhaustedPrompt }, set: { vm.showContextExhaustedPrompt = $0 })) {
            Button(AppLocalized("New Session")) {
                vm.showContextExhaustedPrompt = false
                vm.cancelCompactBeforeSend()
                NotificationCenter.default.post(name: .newChatRequested, object: nil)
            }
            Button(AppLocalized("Clear Chat"), role: .destructive) {
                vm.showContextExhaustedPrompt = false
                vm.cancelCompactBeforeSend()
                vm.clearChat()
            }
            Button(AppLocalized("Cancel"), role: .cancel) {
                vm.cancelCompactBeforeSend()
            }
        } message: {
            Text(AppLocalized("The conversation context has reached its limit. Start a new session or clear the chat to continue."))
        }
        .alert(AppLocalized("Task Running"), isPresented: $showNewChatStopConfirm) {
            Button(AppLocalized("Stop & New Chat"), role: .destructive) {
                vm.stopByUser()
                openNewChat()
            }
            Button(AppLocalized("Cancel"), role: .cancel) {}
        } message: {
            Text(AppLocalized("A task is running in this chat. Starting a new chat will stop it."))
        }
        .alert(AppLocalized("Clear Chat"), isPresented: $showClearChatConfirm) {
            Button(AppLocalized("Clear"), role: .destructive) { vm.clearChat() }
            Button(AppLocalized("Cancel"), role: .cancel) {}
        } message: {
            Text(AppLocalized("All messages in this session will be permanently deleted."))
        }
        .onChange(of: vm.clearChatConfirmRequested) { requested in
            if requested {
                showClearChatConfirm = true
                vm.clearChatConfirmRequested = false
            }
        }
        .alert(AppLocalized("Compact Above"), isPresented: Binding(
            get: { compactConfirmMessageId != nil },
            set: { if !$0 { compactConfirmMessageId = nil } }
        )) {
            Button(AppLocalized("Compact"), role: .destructive) {
                if let id = compactConfirmMessageId {
                    vm.startCompactTask(origin: .longPress) {
                        await vm.compactBefore(id)
                    }
                }
            }
            Button(AppLocalized("Cancel"), role: .cancel) {}
        } message: {
            Text(AppLocalized("Messages above this point will be compacted into a summary. This cannot be undone."))
        }
        .offloadPermissionDialog()
        .environment(\.openPsycheURL, PsycheURLAction { url in
            handlePsycheURLTap(url)
        })
        .environment(\.openImageGallery, OpenImageGalleryAction { presentation in
            imageGallery = presentation
        })
        .fullScreenCover(item: $previewImageFile) { fileURL in
            PsycheImageFilePreviewView(fileURL: fileURL)
        }
        .alert(
            AppLocalized("File Not Found"),
            isPresented: Binding(
                get: { missingPsycheFileName != nil },
                set: { if !$0 { missingPsycheFileName = nil } }
            ),
            presenting: missingPsycheFileName
        ) { _ in
            Button(AppLocalized("OK"), role: .cancel) { missingPsycheFileName = nil }
        } message: { name in
            Text(AppLocalized("\(name) is unavailable. It may have been deleted or not yet synced from iCloud."))
        }
        .fullScreenCover(item: $imageGallery) { presentation in
            MessageImageGallery(items: presentation.items, startIndex: presentation.startIndex)
        }
        .onReceive(NotificationCenter.default.publisher(for: MarkdownImageTapRouter.tappedNotification)) { note in
            handleMarkdownImageTap(note)
        }
        .modifier(DismissImmersiveCoversListener(onDismiss: dismissAllOwnedImmersiveCovers))
        .onReceive(vm.requestComposerFocusSignal) {
            inputFocused = true
        }
        .modifier(ChatInputAppendListener(vm: vm, inputFocused: $inputFocused))
        .modifier(RerunFromToolBlockListener(vm: vm))
        .modifier(ChatSearchHostModifier(search: vm.chatSearch, isActive: $isChatSearchActive,
                                         inputFocused: $inputFocused))
        .fullScreenCover(item: $previewVideoFile) { fileURL in
            PsycheVideoFullscreenPlayer(fileURL: fileURL)
        }
        .sheet(item: $previewAudioFile) { fileURL in
            PsycheAudioPreviewView(fileURL: fileURL)
                .presentationDetents([.large])
                .presentationDragIndicator(.hidden)
        }
        .sheet(item: $previewTextFile) { fileURL in
            PsycheTextPreviewView(fileURL: fileURL)
        }
        .sheet(item: $previewMarkdownFile) { fileURL in
            PsycheMarkdownPreviewView(fileURL: fileURL)
        }
        .quickLookPreview($previewDocumentFile)
        .sheet(item: $shareFile) { fileURL in
            PsycheShareSheet(url: fileURL)
        }
        .sheet(item: $safariURL) { url in
            PsycheLinkPreviewView(url: url, browserPool: vm.browserTabPool, sessionId: vm.sessionId, onExpand: { _ in
                fullBrowserIsLocal = false
                let targetURL = url
                safariURL = nil
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                    fullBrowserURL = targetURL
                }
            })
        }
        .onReceive(PsycheOpenURLBroker.shared.$pendingURL.dropFirst().compactMap { $0 }) { url in
            if PsycheOpenURLBroker.isWebScheme(url.scheme) {
                guard !PsycheOpenURLBroker.shared.toolSheetVisible,
                      !PsycheOpenURLBroker.shared.terminalVisible else { return }
                withAnimation { safariURL = url }
            } else {
                _ = handlePsycheURLTap(url)
            }
            PsycheOpenURLBroker.shared.consume()
        }
        .sheet(item: $previewHTMLFile) { fileURL in
            PsycheHTMLPreviewView(fileURL: fileURL, sessionId: vm.sessionId, onExpand: { _ in
                fullBrowserIsLocal = true
                let targetURL = fileURL
                previewHTMLFile = nil
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                    fullBrowserURL = targetURL
                }
            })
        }
        .fullScreenCover(item: $fullBrowserURL) { url in
            let wasLocal = fullBrowserIsLocal
            PsycheSafariView(url: url, localFile: wasLocal, sessionId: vm.sessionId, onCollapse: {
                fullBrowserURL = nil
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                    if wasLocal {
                        previewHTMLFile = url
                    } else {
                        safariURL = url
                    }
                }
            })
        }
        .sheet(isPresented: $showFileBrowser) {
            NavigationStack {
                let base = RootfsManager.shared.dataPath
                FileBrowserView(rootPath: base, initialPath: base.appendingPathComponent("var/psyche"), rootLabel: "/")
            }
        }
        .sheet(isPresented: $showBrowserSheet) {
            BrowserSheetView(pool: vm.browserTabPool, isAgentBusy: vm.browserTabPool.isAgentBrowsing, onTakeover: {
                vm.browserTakeoverActive = true
            })
        }
        .sheet(isPresented: $showTokenUsage) {
            TokenUsageSheet(vm: cached.vm)
                .presentationDetents([.fraction(0.8), .large])
        }
        .sheet(item: $shareRequest) { request in
            ChatShareSelectionView(request: request)
        }
        .onReceive(NotificationCenter.default.publisher(for: .chatShareDebugOpen)) { note in
            guard let target = note.object as? (sessionId: String, messageId: UUID),
                  target.sessionId == vm.sessionId else { return }
            openSharePicker(selecting: target.messageId)
        }
        .sheet(isPresented: $showSessionSkills) {
            SessionSkillsView(sessionId: vm.sessionId) {
                await vm.ensureSessionReturningId()
            }
        }
        .sheet(isPresented: $showSessionMCPs) {
            SessionMCPsView(sessionId: vm.sessionId) {
                await vm.ensureSessionReturningId()
            }
        }
        .sheet(isPresented: $showSessionMemory) {
            SessionMemoryView(vm: cached.vm)
        }
        )
    }

    private var bodyChunkC: AnyView {
        AnyView(
            bodyChunkB
        .sheet(isPresented: $showMoveToSheet) {
            // [T-ios-moveto-seed] Seed the picker with the last list the
            // sidebar loaded. Read synchronously here because ViewModelCache is
            // @MainActor and so is this body — no actor hop, no await, so the
            // sheet has rows to draw on its very first frame. Its `.task` still
            // runs and replaces them with the authoritative query.
            MoveToSessionSheet(currentSessionId: vm.sessionId,
                               initialSessions: ViewModelCache.recentSessionsSeed) { targetId in
                let movedText = vm.inputText
                let movedAttachments = vm.attachments
                let stash = ViewModelCache.PendingTransfer(
                    targetId: targetId,
                    inputText: movedText,
                    attachments: movedAttachments
                )
                ViewModelCache.pendingTransfer = stash
                vm.inputText = ""
                vm.attachments.removeAll()
                hasInjectedShareContent = false
                DispatchQueue.main.asyncAfter(deadline: .now() + ViewModelCache.PendingTransfer.staleAfter) {
                    guard let stranded = ViewModelCache.pendingTransfer,
                          stranded.targetId == targetId,
                          stranded.createdAt == stash.createdAt else { return }
                    ViewModelCache.pendingTransfer = nil
                    psycheLogger.info("[MoveTo] Transfer to \(targetId) was never consumed — restoring content to source session")
                    if vm.inputText.isEmpty {
                        vm.inputText = movedText
                    } else if !movedText.isEmpty {
                        vm.inputText += "\n" + movedText
                    }
                    vm.attachments.append(contentsOf: movedAttachments)
                }
                inputFocused = false
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                    NotificationCenter.default.post(
                        name: .moveInputToSession,
                        object: nil,
                        userInfo: ["targetId": targetId]
                    )
                }
            }
        }
        .fullScreenCover(isPresented: $showTerminal) {
            terminalInitCommand = nil
        } content: {
            NavigationStack {
                ISHTerminalView(sessionId: vm.sessionId, showCloseButton: true, initCommand: terminalInitCommand)
                    .onAppear {
                        if let sid = vm.sessionId {
                            psycheLogger.info("🔍MOUNT Terminal onAppear — re-mounting psyche for session \(sid)")
                            vm.mountPsyche(for: sid)
                        } else {
                            psycheLogger.info("🔍MOUNT Terminal onAppear — no sessionId, skipping mount")
                        }
                    }
            }
            .preferredColorScheme(.dark)
        }
        .modifier(ComposerMediaSheetsModifier(
            showPhotoLibrary: $showPhotoPicker,
            showCamera: $showCamera,
            onImportPhotos: { [vm] assets in
                vm.importPhotoLibraryAssets(assets)
            },
            onCapturePhoto: { [vm] image in
                psycheLogger.info("[QuickAction] Camera sheet onCapture size=\(Int(image.size.width))x\(Int(image.size.height))")
                vm.addImageAttachment(image)
            },
            onCameraPresented: {
                psycheLogger.info("[QuickAction] camera sheet onAppear — notifying workflow")
                QuickActionWorkflow.shared.markCoverPresented()
            }
        ))
        .fileImporter(
            isPresented: $showDocumentPicker,
            allowedContentTypes: [.image, .pdf, .plainText, .json, .sourceCode, .presentation, .spreadsheet, .data],
            allowsMultipleSelection: true
        ) { result in
            switch result {
            case .success(let urls):
                for url in urls {
                    vm.addFileAttachment(from: url)
                }
            case .failure(let error):
                psycheLogger.error("File import failed: \(error.localizedDescription)")
            }
        }
        .onReceive(AlwaysOnController.shared.$visibleEffective.removeDuplicates()) { keepAwakeThisChat = $0 }
        .onReceive(AlwaysOnController.shared.$visibleScreenSaverNow.removeDuplicates()) { screenSaverNowThisChat = $0 }
        .onChange(of: vm.sessionId) { newId in
            if let newId { AIChatViewModel.activeSessionId = newId }
            if let newId, isChatViewVisible {
                AlwaysOnController.shared.chatKeyChanged(from: vm.draftId, to: newId)
            }
        }
        .onAppear {
            handleViewAppear()
        }
        .observingQuickActions(modifier: quickActionObserver)
        .onChange(of: vm.sessionId) { _ in
            refreshTitlePillSession()
        }
        .onReceive(NotificationCenter.default.publisher(for: .sessionDidUpdate)) { note in
            guard let sid = vm.sessionId,
                  let updatedId = note.object as? String,
                  updatedId == sid else { return }
            refreshTitlePillSession()
        }
        .onChange(of: shareCoordinator.bufferVersion) { newVersion in
            psycheLogger.info("[Share] AIChatView.onChange(bufferVersion)=\(newVersion) sessionId=\(sessionId ?? "nil") draftId=\(draftId ?? "nil") hasBuffer=\(shareCoordinator.pendingShareBuffer != nil)")
            injectPendingShareIfNeeded()
        }
        .background(ViewWillDisappearHook(action: { [composerActions, composerAttachmentPanel, pageLeaveLatch] in
            pageLeaveLatch.markLeaving()
            composerAttachmentPanel.cancel()
            _ = composerActions.send(.releaseFocus)
            let keyWindow = UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .flatMap(\.windows)
                .first(where: \.isKeyWindow)
            if let keyWindow, keyWindow.endEditing(true) {
                AppLogger(category: "InputBarLayout").info("chat viewWillDisappear — released the keyboard before the transition")
            }
        }, onWillAppear: { [pageLeaveLatch] in
            pageLeaveLatch.markAppeared()
        }))
        )
    }

    private var bodyChunkD: AnyView {
        AnyView(
            bodyChunkC
        .onDisappear {
            composerAttachmentPanel.cancel()
            isChatViewVisible = false
            CrashBreadcrumbs.record("page.hide",
                                    detail: "chat:" + CrashBreadcrumbs.hash8(vm.sessionId ?? vm.draftId ?? "draft"))
            AlwaysOnController.shared.chatDisappeared(key: vm.sessionId ?? vm.draftId)
            // [T-voice-inputbar-collapse-selfheal] The health probe must not
            // outlive the view — its report would describe a composer that no
            // longer exists.
            inputBarHealthProbe?.cancel()
            inputBarHealthProbe = nil
            voiceVM.abandonFinishForSend(.chatLeft)
            if speechManager.state == .recording {
                speechManager.stopRecording()
            }
            inputFocused = false
            let keyWindow = UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .flatMap(\.windows)
                .first(where: \.isKeyWindow)
            if let keyWindow, keyWindow.endEditing(true) {
                AppLogger(category: "InputBarLayout").info("chat onDisappear — released a lingering first responder (would have left a phantom keyboard inset on the window)")
            }
            ViewModelCache.shared.parkNewChatIfUnsent(vm, groupId: initialGroupId)
            psycheLogger.info("🔑DRAFT AIChatView.onDisappear vm=\(vm.vmInstanceId) sessionId=\(sessionId ?? "nil") draftId=\(draftId ?? "nil") vm.sessionId=\(vm.sessionId ?? "nil") vm.isProcessing=\(vm.isProcessing)")
        }
        .ignoresSafeArea(
            .keyboard,
            edges: ((voiceInputActive && !voiceVM.isEditingTranscript)
                || keyboardUndocked || composerAttachmentPanel.keyboardReservation > 0) ? .bottom : []
        )
        .onChange(of: inputFocused) { focused in
            if focused {
                composerAttachmentPanel.expectKeyboard()
            } else {
                composerAttachmentPanel.cancelKeyboardExpectation()
                composerFocusLossRevision &+= 1
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)) { note in
            guard let frame = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else { return }
            let screen = (note.object as? UIScreen)
                ?? UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.screen }.first
            guard let bounds = screen?.bounds else { return }
            let undocked = KeyboardDockRules.isUndocked(keyboardFrame: frame, screenBounds: bounds)
            let keyboardTop: CGFloat? = (frame.minY >= bounds.height - 1 || undocked) ? nil : frame.minY
            if keyboardTop != composerKeyboardTopY { composerKeyboardTopY = keyboardTop }
            guard UIDevice.current.userInterfaceIdiom == .pad else { return }
            if undocked != keyboardUndocked {
                keyboardUndocked = undocked
                AppLogger(category: "InputBarLayout").info("[FloatingKeyboard] keyboard \(undocked ? "undocked/floating — composer stays put" : "docked or hidden — normal avoidance") frame=\(frame) screen=\(bounds)")
            }
        }
        .onChange(of: scenePhase) { phase in
            if phase == .active {
                inputBarHeightDebounce?.cancel()
                inputBarHeightDebounce = nil
                let committedH = inputBarHeight
                let latestH = latestInputBarFrameH
                let sinceReport = inputBarLastGeometryAt.map { CFAbsoluteTimeGetCurrent() - $0 } ?? -1
                if didSeedInputBarHeight,
                   latestH <= 0 || abs(latestH - committedH) > 0.5 {
                    didSeedInputBarHeight = false
                    AppLogger(category: "InputBarLayout").info("[voice-bgfg] scene active — composer geometry stale (committed=\(committedH) latest=\(latestH) lastReport=\(String(format: "%.1f", sinceReport))s ago); re-arming seed so the next callback re-measures")
                }

                inputBarHealthProbe?.cancel()
                let probeBaseline = inputBarGeometryTick
                inputBarHealthProbe = Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(900))
                    guard !Task.isCancelled else { return }
                    let ticked = inputBarGeometryTick != probeBaseline
                    let age = inputBarLastGeometryAt.map { CFAbsoluteTimeGetCurrent() - $0 } ?? -1
                    if ticked {
                        AppLogger(category: "InputBarLayout").info("[InputBarHealth] OK after foreground — composer re-reported geometry (h=\(latestInputBarFrameH) committed=\(inputBarHeight))")
                    } else {
                        AppLogger(category: "InputBarLayout").error("[InputBarHealth] STALLED — no geometry callback 900ms after foreground. committed=\(inputBarHeight) latest=\(latestInputBarFrameH) lastReport=\(String(format: "%.1f", age))s ago voice=\(voiceInputActive) editing=\(voiceVM.isEditingTranscript) seeded=\(didSeedInputBarHeight). The composer host is not laying out; expect a blank bottom area. Leaving and re-entering the session rebuilds it.")
                    }
                }
                if voiceInputActive && !voiceVM.isEditingTranscript {
                    let keyWindow = UIApplication.shared.connectedScenes
                        .compactMap { $0 as? UIWindowScene }
                        .flatMap(\.windows)
                        .first(where: \.isKeyWindow)
                    if let keyWindow, keyWindow.endEditing(true) {
                        AppLogger(category: "InputBarLayout").info("[voice-bgfg] scene active — released a resurrected responder (voice mode, not editing)")
                    }
                }
            }
            if phase != .active, voiceInputActive, !voiceVM.isEditingTranscript {
                let keyWindow = UIApplication.shared.connectedScenes
                    .compactMap { $0 as? UIWindowScene }
                    .flatMap(\.windows)
                    .first(where: \.isKeyWindow)
                if let keyWindow {
                    let hadResponder = keyWindow.endEditing(true)
                    UIView.performWithoutAnimation { keyWindow.layoutIfNeeded() }
                    AppLogger(category: "InputBarLayout").info("[voice-bgfg] scene \(phase == .inactive ? "inactive" : "background") — forced keyboard-dismiss completion (hadResponder=\(hadResponder)) voice=\(voiceInputActive) editing=\(voiceVM.isEditingTranscript)")
                }
            }
            if phase != .active, speechManager.state == .recording {
                speechManager.stopRecording()
            }
        }
        .onChange(of: deepLink.showTerminal) { show in
            if show {
                terminalInitCommand = deepLink.terminalInitCommand
                showTerminal = true
                deepLink.showTerminal = false
                deepLink.terminalInitCommand = nil
            }
        }
        .announceChatTurnEnd(isProcessing: vm.isProcessing) {
            if vm.userDidCancel { return .stopped }
            if vm.errorMessage != nil { return .failed }
            return .finished
        }
        .onChange(of: vm.isProcessing) { processing in
            handleProcessingChange(processing)
        }
        .environmentObject(vm)
        )
    }

    var body: some View {
        bodyChunkD
    }
}
