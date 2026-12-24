//
//  BotRoomChatView.swift
//  Psyche - Multi-Bot Group Room Chat & Settings UI
//

import Combine
import Photos
import SwiftUI
import UniformTypeIdentifiers
import UIKit

private let roomPsycheViolet = Color(red: 0.45, green: 0.34, blue: 0.96)

/// Holds the post-recognition send callback for the room's deferred voice
/// send, mirroring `ComposerActionChannel` in the main chat: the closure kept
/// by `VoiceInputViewModel.finishCaptureForSend` retains only this relay rather
/// than a whole `BotRoomChatView` value.
@MainActor
private final class RoomSendRelay {
    var submitAfterVoice: (() -> Void)?
}

struct BotRoomChatView: View {
    let roomId: String

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.scenePhase) private var scenePhase

    @ObservedObject private var botRoomStore = BotRoomStore.shared
    @ObservedObject private var botStore = BotStore.shared
    @ObservedObject private var orchestrator = BotRoomOrchestrator.shared
    /// Tracks the software keyboard so the capsule only switches to its
    /// keyboard-raised bottom inset when a keyboard is actually on screen
    /// (hardware-keyboard focus and interactive dismissal keep the resting
    /// concentric inset instead of floating the composer upward).
    @StateObject private var keyboard = PsycheKeyboardObserver()
    @StateObject private var composerAttachmentPanel = ComposerAttachmentPanel()
    @StateObject private var draftAttachments = RoomDraftAttachmentStore()
    @StateObject private var speechManager = SpeechRecognitionManager.shared
    @StateObject private var voiceVM = VoiceInputViewModel()

    @State private var roomRows: [RoomRow] = []
    @State private var viewportHeight: CGFloat = 0
    @State private var awayFromBottom = false
    @State private var reloadGeneration = 0
    @State private var hasLoadedMessages = false
    @State private var draftText = ""
    @State private var showSettingsSheet = false
    @State private var showRoomCamera = false
    @State private var showRoomPhotoPicker = false
    @State private var showRoomDocumentPicker = false
    @State private var voiceInputActive = false
    @State private var lastRecognizedLength = 0
    @State private var isSubmittingDraft = false
    @State private var draftPreviewTarget: AttachmentPreviewTarget?
    @State private var sendRelay = RoomSendRelay()
    /// Measured height of the room's bottom chrome (banners + composer). Used as
    /// the transparent bottom scroll inset so the list clears the composer that
    /// now lives in the pull-up sheet host overlay.
    @State private var roomBottomOverlayHeight: CGFloat = 0
    @State private var roomBarHeight: CGFloat = 0
    @FocusState private var isComposerFocused: Bool

    private var room: BotRoom? {
        botRoomStore.room(id: roomId)
    }

    private var memberBots: [BotProfile] {
        guard let room else { return [] }
        return room.memberBotIds.compactMap { id in
            guard let bot = botStore.bot(id: id), !bot.isPrivate else { return nil }
            return bot
        }
    }

    private var heldBotIds: Set<String> {
        room.map { Set($0.holds.keys) } ?? []
    }

    private var memberSubtitle: String {
        guard let room else { return "" }
        let count = room.memberBotIds.count
        let base = count == 1 ? AppLocalized("1 bot") : AppLocalized("\(count) bots")
        let muted = room.memberBotIds.filter { room.holds[$0] != nil }.count
        if muted > 0 {
            return AppLocalized("\(base) · \(muted) muted")
        }
        return base
    }

    private var isRoundActive: Bool {
        orchestrator.activeRoundRoomIds.contains(roomId)
    }

    private var activeSpeakerBot: BotProfile? {
        guard let speakerId = orchestrator.activeSpeakerByRoom[roomId] else { return nil }
        return botStore.bot(id: speakerId)
    }

    private var activeSpeakerName: String {
        if let speakerBot = activeSpeakerBot {
            return speakerBot.name
        }
        if let speakerId = orchestrator.activeSpeakerByRoom[roomId], !speakerId.isEmpty {
            return speakerId
        }
        return "Bot"
    }

    private var activeMentionMatch: (range: Range<String.Index>, query: String)? {
        guard let atIndex = draftText.lastIndex(of: "@") else { return nil }
        if atIndex > draftText.startIndex {
            let before = draftText[draftText.index(before: atIndex)]
            guard before.isWhitespace else { return nil }
        }
        let afterAt = draftText.index(after: atIndex)
        let query = String(draftText[afterAt...])
        guard !query.contains(where: { $0.isWhitespace }) else { return nil }
        return (atIndex..<draftText.endIndex, query)
    }

    private var showEveryoneMentionChip: Bool {
        guard let match = activeMentionMatch else { return false }
        let q = match.query.trimmingCharacters(in: .whitespacesAndNewlines)
        if q.isEmpty { return true }
        return "everyone".localizedCaseInsensitiveContains(q)
            || "all".localizedCaseInsensitiveContains(q)
    }

    private var matchingMentionBots: [BotProfile] {
        guard let match = activeMentionMatch else { return [] }
        let q = match.query.trimmingCharacters(in: .whitespacesAndNewlines)
        if q.isEmpty { return memberBots }
        return memberBots.filter { $0.name.localizedCaseInsensitiveContains(q) }
    }

    private var trimmedDraft: String {
        draftText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var composerFocusBinding: Binding<Bool> {
        Binding(
            get: { isComposerFocused },
            set: { isComposerFocused = $0 }
        )
    }

    private var hasDraftAttachments: Bool {
        !draftAttachments.attachments.isEmpty
    }

    /// True while voice input is still listening/capturing audio that has to
    /// become draft text, or while recognition is already destined for send.
    private var voiceOwesText: Bool {
        voiceInputActive && (voiceVM.hasUntranscribedAudio || voiceVM.isFinishingForSend)
    }

    private var isWaitingToSendVoice: Bool {
        voiceInputActive && voiceVM.isFinishingForSend
    }

    private var canSendDraft: Bool {
        guard !isSubmittingDraft, !draftAttachments.hasLoadingAttachments else { return false }
        return !trimmedDraft.isEmpty || draftAttachments.hasReadyAttachments || voiceOwesText
    }

    private var showsRoomTrailingControl: Bool {
        if isRoundActive || isSubmittingDraft || isWaitingToSendVoice || voiceOwesText { return true }
        return !trimmedDraft.isEmpty || hasDraftAttachments
    }

    /// The stop-round control only wins while there is nothing to send; a
    /// ready draft attachment (even with empty text) flips the ellipse to Send.
    private var showsRoomStopControl: Bool {
        isRoundActive && trimmedDraft.isEmpty && !draftAttachments.hasReadyAttachments
            && !voiceOwesText && !isSubmittingDraft
    }

    private var roomTimeline: some View {
        let visibleHeight = viewportHeight - roomBottomOverlayHeight - composerAttachmentPanel.keyboardReservation
        let timelineSpace = roomId
        return ScrollViewReader { proxy in
            ScrollView {
                if let room {
                    if hasLoadedMessages && roomRows.isEmpty {
                        emptyRoomState(room: room)
                    } else {
                        LazyVStack(spacing: 0) {
                            ForEach(roomRows) { row in
                                roomRow(row)
                                    .id(row.id)
                            }
                        }
                        .padding(.horizontal, BotBubbleMetrics.rowMargin)
                        .padding(.vertical, PsycheSpacing.md)
                        .onGeometryChange(for: Bool.self) { geometry in
                            visibleHeight > 0 && geometry.frame(in: .named(timelineSpace)).maxY > visibleHeight + 80
                        } action: { awayFromBottom = $0 }
                    }
                } else {
                    Text("Room not found")
                        .font(PsycheTypography.bodyMedium)
                        .foregroundStyle(PsycheColors.textSecondary)
                        .frame(maxWidth: .infinity)
                        .padding(.top, PsycheSpacing.xxxl)
                }
            }
            .coordinateSpace(name: timelineSpace)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { viewportHeight = $0 }
            // Only a drag on the timeline should dismiss the keyboard.
            // Posting a message scrolls to the latest row programmatically.
            .scrollDismissesKeyboard(.interactively)
            .background(PsycheColors.bgCanvas.ignoresSafeArea())
            // The composer lives in the pull-up host overlay below the list. A
            // transparent inset only reserves its height for scroll indicators
            // and scroll-to-bottom: hosting the composer inside the inset would
            // clip the expanded sheet to the inset's bounds and drop hit-testing.
            .safeAreaInset(edge: .bottom, spacing: 0) {
                // While the attachment panel reserves keyboard space the
                // composer is lifted by that reservation (see the host padding
                // below), so the list also clears the reserved band.
                Color.clear
                    .frame(height: roomBottomOverlayHeight + composerAttachmentPanel.keyboardReservation)
                    .allowsHitTesting(false)
            }
            .overlay(alignment: .bottom) {
                if awayFromBottom && !roomRows.isEmpty {
                    let compact = UIDevice.current.userInterfaceIdiom == .phone && horizontalSizeClass == .compact
                    let raised = keyboard.isVisible || composerAttachmentPanel.keyboardReservation > 0
                        || composerAttachmentPanel.keyboardExpected
                    let insets = PsycheComposerGeometry.outerInsets(edgeToEdge: compact, raised: raised)
                    Button {
                        scrollToBottom(proxy: proxy, targetId: roomRows.last?.id)
                    } label: {
                        PsycheIconView(.arrowDown, size: 22)
                            .foregroundStyle(PsycheColors.textPrimary)
                            .frame(width: 44, height: 44)
                            .modifier(FloatingCircleButtonSurface())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text("Scroll to bottom"))
                    .frame(maxWidth: horizontalSizeClass == .regular ? 900 : .infinity, alignment: .trailing)
                    .padding(.horizontal, insets.leading)
                    .padding(.bottom, roomJumpInset + composerAttachmentPanel.keyboardReservation)
                    .transition(.scale.combined(with: .opacity))
                }
            }
            .onChange(of: roomRows.last?.id) { lastId in
                scrollToBottom(proxy: proxy, targetId: lastId)
            }
            .onAppear {
                scrollToBottom(proxy: proxy, targetId: roomRows.last?.id, animated: false)
            }
        }
    }

    // Exclude the pull handle band at the center. If a banner occupies
    // that space, keep the jump button above it instead.
    private var roomJumpInset: CGFloat {
        let handle = ComposerPullUpSheetMetrics.reservedTopHeight + 2 * PsycheSpacing.xs
        let hasOverlay = isRoundActive || activeMentionMatch != nil || roomBottomOverlayHeight > roomBarHeight + PsycheSpacing.xs + 1
        return max(0, roomBottomOverlayHeight - (hasOverlay ? 0 : handle)) + 8
    }

    private var roomComposerHost: some View {
        // Groups have no shared model, so the pull-up sheet lists each member's
        // own default model read-only. The keyboard collapses as soon as a pull
        // begins; the sheet needs the full height behind the composer.
        ComposerPullUpSheetHost(
            configuration: .roomMemberModels,
            // The attachment keyboard sheet owns the space under the composer
            // while it is open; hide the handle instead of letting a model
            // drag unfold behind that panel.
            isHandleVisible: room != nil && composerAttachmentPanel.keyboardReservation == 0,
            sheetContentRevision: roomId,
            onPullBegan: {
                isComposerFocused = false
            }
        ) {
            bottomOverlayStack
                .onGeometryChange(for: CGFloat.self) { proxy in
                    proxy.size.height
                } action: { height in
                    guard height > 0, abs(height - roomBottomOverlayHeight) > 0.5 else { return }
                    roomBottomOverlayHeight = height
                }
        } sheetContent: { _ in
            RoomMemberModelsSheet(roomId: roomId)
        }
        .padding(.bottom, composerAttachmentPanel.keyboardReservation)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            roomTimeline
            roomComposerHost
        }
        // Same opt-out as AIChatView: while the attachment panel reserves
        // keyboard space (the keyboard is dismissing under it) or voice mode
        // owns the bottom, the whole layout — list, host and composer — stays
        // anchored to the screen bottom. Leaving keyboard avoidance active here
        // lifted the host by the keyboard height ON TOP of its reservation
        // padding, so the composer bounced up and back down during the handoff.
        .ignoresSafeArea(
            .keyboard,
            edges: (voiceInputActive || composerAttachmentPanel.keyboardReservation > 0) ? .bottom : []
        )
        .safeAreaInset(edge: .top, spacing: 0) {
            roomHeader.background { ChatHeaderFade() }
        }
        .toolbar(.hidden, for: .navigationBar)
        .background {
            ViewWillDisappearHook(action: { isComposerFocused = false })
        }
        .sheet(isPresented: $showSettingsSheet) {
            if let room {
                BotRoomSettingsSheet(room: room) {
                    showSettingsSheet = false
                    dismiss()
                }
            }
        }
        .sheet(item: $draftPreviewTarget) { target in
            AttachmentPreviewSheet(
                attachments: draftAttachments.readyAttachments,
                initialID: target.id,
                onDone: { draftPreviewTarget = nil }
            )
        }
        .modifier(ComposerMediaSheetsModifier(
            showPhotoLibrary: $showRoomPhotoPicker,
            showCamera: $showRoomCamera,
            onImportPhotos: { [draftAttachments] assets in
                draftAttachments.importPhotoLibraryAssets(assets)
            },
            onCapturePhoto: { [draftAttachments] image in
                draftAttachments.addCameraPhoto(image)
            }
        ))
        .fileImporter(
            isPresented: $showRoomDocumentPicker,
            allowedContentTypes: [.image, .pdf, .plainText, .json, .sourceCode, .presentation, .spreadsheet, .data],
            allowsMultipleSelection: true
        ) { result in
            if case .success(let urls) = result {
                draftAttachments.importFiles(urls)
            }
        }
        .onChange(of: isComposerFocused) { focused in
            if focused {
                composerAttachmentPanel.expectKeyboard()
            } else {
                composerAttachmentPanel.cancelKeyboardExpectation()
            }
        }
        .onChange(of: scenePhase) { phase in
            guard phase != .active else { return }
            if speechManager.state == .recording {
                speechManager.stopRecording()
            }
        }
        .onReceive(speechManager.$recognizedText) { text in
            guard speechManager.state == .recording || !text.isEmpty else { return }
            // Append only the new delta so existing typed text is preserved.
            let newLength = text.count
            if newLength > lastRecognizedLength {
                let delta = String(text.dropFirst(lastRecognizedLength))
                draftText += delta
            }
            lastRecognizedLength = newLength
        }
        .onAppear {
            sendRelay.submitAfterVoice = { submitAfterVoice() }
            if speechManager.state != .recording {
                speechManager.recognizedText = ""
            }
            lastRecognizedLength = 0
        }
        .onDisappear {
            sendRelay.submitAfterVoice = nil
            composerAttachmentPanel.cancel()
            voiceVM.abandonFinishForSend(.chatLeft)
            voiceVM.stopListening()
            if speechManager.state == .recording {
                speechManager.stopRecording()
            }
            speechManager.recognizedText = ""
            lastRecognizedLength = 0
            draftAttachments.cleanup()
        }
        .task(id: roomId) {
            await reloadMessages()
        }
        .onReceive(NotificationCenter.default.publisher(for: .botHandoffsDidChange)) { _ in
            Task { await reloadMessages() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .botRoomsDidChange)) { _ in
            Task { await reloadMessages() }
        }
        .onChange(of: orchestrator.activeSpeakerByRoom[roomId]) { _ in
            Task { await reloadMessages() }
        }
    }

    // Keep the header in this page's coordinate space throughout an
    // interactive pop, including a partial swipe that is cancelled.
    private var roomHeader: some View {
        HStack(spacing: 10) {
            Button { dismiss() } label: {
                PsycheIconView(.chevronLeft, size: PsycheIconMetrics.prominent)
                    .flipsForRightToLeftLayoutDirection(true)
                    .frame(width: 44, height: 44)
                    .contentShape(Circle())
            }
            .modifier(PsycheFloatingGlassSurface(shape: Circle(), interactive: true))
            .accessibilityLabel(Text("Back"))

            Button(action: openRoomSettings) {
                VStack(spacing: 1) {
                    Text(verbatim: room?.name ?? AppLocalized("Room"))
                        .font(PsycheTypography.titleSmall)
                        .foregroundStyle(PsycheColors.textPrimary)
                    if !memberSubtitle.isEmpty {
                        Text(verbatim: memberSubtitle)
                            .font(.caption)
                            .foregroundStyle(PsycheColors.textSecondary)
                    }
                }
                .lineLimit(1)
                .frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(Rectangle())
            }
            .disabled(room == nil)
            .accessibilityHint(Text("Opens room settings"))

            Button(action: openRoomSettings) {
                PsycheIconView(.sliders, size: PsycheIconMetrics.action)
                    .frame(width: 44, height: 44)
                    .contentShape(Circle())
            }
            .modifier(PsycheFloatingGlassSurface(shape: Circle(), interactive: true))
            .disabled(room == nil)
            .accessibilityLabel(Text("Room Settings"))
        }
        .buttonStyle(.plain)
        .foregroundStyle(PsycheColors.iconPrimary)
        .padding(.horizontal, 16)
        .frame(height: 56)
    }

    private func openRoomSettings() {
        isComposerFocused = false
        showSettingsSheet = true
    }

    // MARK: - Empty Room State

    @ViewBuilder
    private func emptyRoomState(room: BotRoom) -> some View {
        VStack(spacing: PsycheSpacing.lg) {
            Spacer(minLength: PsycheSpacing.xxxl)

            stackedMemberAvatars(room: room)

            VStack(spacing: PsycheSpacing.xs) {
                Text(verbatim: room.name)
                    .font(PsycheTypography.titleLarge)
                    .foregroundStyle(PsycheColors.textPrimary)
                    .multilineTextAlignment(.center)

                if !room.topic.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text(verbatim: room.topic)
                        .font(PsycheTypography.bodyMedium)
                        .foregroundStyle(PsycheColors.textSecondary)
                        .multilineTextAlignment(.center)
                } else {
                    Text("Mention @everyone or a specific Bot to start the conversation.")
                        .font(PsycheTypography.bodyMedium)
                        .foregroundStyle(PsycheColors.textSecondary)
                        .multilineTextAlignment(.center)
                }
            }
            .padding(.horizontal, PsycheSpacing.xl)

            VStack(spacing: PsycheSpacing.sm) {
                Button {
                    draftText = "@everyone "
                    isComposerFocused = true
                } label: {
                    HStack(spacing: PsycheSpacing.xsPlus) {
                        PsycheIconView(systemName: "at", size: 13)
                        Text("Ask @everyone")
                            .font(PsycheTypography.labelLarge)
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, PsycheSpacing.lg)
                    .padding(.vertical, PsycheSpacing.smPlus)
                    .background(roomPsycheViolet, in: Capsule())
                }
                .buttonStyle(PsychePressableButtonStyle())

                if let firstBot = memberBots.first {
                    HStack(spacing: PsycheSpacing.sm) {
                        quickStarterButton(
                            title: AppLocalized("Introduce yourselves"),
                            prompt: AppLocalized("@everyone Please briefly introduce yourselves and your roles.")
                        )
                        quickStarterButton(
                            title: AppLocalized("Ask @\(firstBot.name)"),
                            draftPrefix: "@\(firstBot.name) "
                        )
                    }
                }
            }

            Spacer(minLength: PsycheSpacing.xxl)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, PsycheSpacing.lg)
    }

    private func quickStarterButton(title: String, prompt: String? = nil, draftPrefix: String? = nil) -> some View {
        Button {
            if let prompt {
                submitText(prompt)
            } else if let draftPrefix {
                draftText = draftPrefix
                isComposerFocused = true
            }
        } label: {
            Text(verbatim: title)
                .font(PsycheTypography.labelMedium)
                .foregroundStyle(PsycheColors.textPrimary)
                .padding(.horizontal, PsycheSpacing.md)
                .padding(.vertical, PsycheSpacing.sm)
                .background(PsycheColors.bgElevatedPrimary, in: Capsule())
                .overlay {
                    Capsule()
                        .strokeBorder(PsycheColors.borderDefault, lineWidth: PsycheSpacing.px)
                        .allowsHitTesting(false)
                }
        }
        .buttonStyle(PsychePressableButtonStyle())
    }

    private func stackedMemberAvatars(room: BotRoom) -> some View {
        let displayed = Array(memberBots.prefix(4))
        return HStack(spacing: -10) {
            if displayed.isEmpty {
                Text(room.icon.isEmpty ? "💬" : room.icon)
                    .font(.system(size: 36))
                    .frame(width: 54, height: 54)
                    .background(PsycheColors.bgListIcon, in: Circle())
            } else {
                ForEach(Array(displayed.enumerated()), id: \.element.id) { index, bot in
                    BloubAvatar(
                        name: bot.name,
                        size: 44, botID: bot.id,
                        ringColor: PsycheColors.bgCanvas,
                        ringWidth: displayed.count > 1 ? 3 : 0,
                        activity: activeSpeakerBot?.id == bot.id ? .thinking : .idle,
                        live: activeSpeakerBot?.id == bot.id,
                        shape: bot.flatShape, expression: bot.flatExpression, hex: bot.flatColor
                    )
                    .zIndex(Double(index))
                }
            }
        }
        .accessibilityHidden(true)
    }

    // MARK: - Bottom Overlay (Live Speaker, @Mention Strip, Composer)

    private var bottomOverlayStack: some View {
        VStack(spacing: PsycheSpacing.sm) {
            roomApprovalBanners

            if isRoundActive {
                liveSpeakerBanner
                    .padding(.horizontal, PsycheSpacing.lg)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }

            if activeMentionMatch != nil, showEveryoneMentionChip || !matchingMentionBots.isEmpty {
                mentionAutocompleteStrip
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }

            composerBar
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { roomBarHeight = $0 }
        }
        .padding(.top, PsycheSpacing.xs)
        .animation(PsycheMotion.resolved(PsycheMotion.quick, reduceMotion: reduceMotion), value: isRoundActive)
        .animation(PsycheMotion.resolved(PsycheMotion.quick, reduceMotion: reduceMotion), value: activeMentionMatch?.query)
    }

    /// Pending tool-approval cards for member bots' room sessions.
    /// Room turns run in `room-<roomId>-<botId>` sessions, and an `.ask` tool
    /// call suspends inside `BotApprovalCenter` until someone approves or
    /// denies it. Without this host the room shows "… is replying…" forever
    /// with no visible way to answer the request.
    private var roomApprovalBanners: some View {
        ForEach(room?.memberBotIds ?? [], id: \.self) { botId in
            BotApprovalBannerHost(sessionId: BotRoom.sessionId(roomId: roomId, botId: botId))
        }
    }

    private var liveSpeakerBanner: some View {
        HStack(spacing: PsycheSpacing.sm) {
            if let speakerBot = activeSpeakerBot {
                BloubAvatar(name: speakerBot.name, size: 24, botID: speakerBot.id, activity: .play)
                    .frame(width: 24, height: 24)
            }
            ProgressView()
                .controlSize(.small)
                .tint(roomPsycheViolet)

            Text("\(activeSpeakerName) is replying…")
                .font(PsycheTypography.labelMedium)
                .foregroundStyle(PsycheColors.textPrimary)
                .lineLimit(1)

            Spacer(minLength: PsycheSpacing.xs)

            Button {
                orchestrator.stopRound(roomId: roomId)
            } label: {
                Text("Stop")
                    .font(PsycheTypography.labelMedium)
                    .foregroundStyle(PsycheColors.statusErrorText)
                    .padding(.horizontal, PsycheSpacing.smPlus)
                    .padding(.vertical, PsycheSpacing.xs)
                    .background(PsycheColors.statusErrorBg.opacity(0.85), in: Capsule())
            }
            .buttonStyle(PsychePressableButtonStyle())
        }
        .padding(.horizontal, PsycheSpacing.md)
        .padding(.vertical, PsycheSpacing.sm)
        .modifier(PsycheFloatingGlassSurface(shape: Capsule(), interactive: true))
    }

    private var mentionAutocompleteStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: PsycheSpacing.sm) {
                if showEveryoneMentionChip {
                    Button {
                        applyMentionCompletion("everyone")
                    } label: {
                        HStack(spacing: PsycheSpacing.xs) {
                            PsycheIconView(systemName: "person.2.fill", size: 11)
                            Text("@everyone")
                                .font(PsycheTypography.labelMedium)
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, PsycheSpacing.md)
                        .padding(.vertical, PsycheSpacing.xsPlus)
                        .background(roomPsycheViolet, in: Capsule())
                    }
                    .buttonStyle(PsychePressableButtonStyle())
                }

                ForEach(matchingMentionBots) { bot in
                    let isHeld = heldBotIds.contains(bot.id)
                    Button {
                        applyMentionCompletion(bot.name)
                    } label: {
                        HStack(spacing: PsycheSpacing.xsPlus) {
                            BloubAvatar(name: bot.name, size: 18, botID: bot.id)
                            Text(verbatim: "@\(bot.name)")
                                .font(PsycheTypography.labelMedium)
                                .foregroundStyle(PsycheColors.textPrimary)
                            if isHeld {
                                PsycheIconView(.speakerMuted, size: PsycheIconMetrics.badge)
                                    .foregroundStyle(PsycheColors.textTertiary)
                            }
                        }
                        .opacity(isHeld ? 0.6 : 1.0)
                        .padding(.horizontal, PsycheSpacing.smPlus)
                        .padding(.vertical, PsycheSpacing.xsPlus)
                        .modifier(PsycheFloatingGlassSurface(shape: Capsule(), interactive: true))
                    }
                    .buttonStyle(PsychePressableButtonStyle())
                }
            }
            .padding(.horizontal, PsycheSpacing.mdPlus)
            .padding(.vertical, 2)
        }
    }

    /// Room title used by the fixed "Chat with <room>" placeholder.
    private var roomComposerPlaceholder: String {
        let name = (room?.name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let resolved = name.isEmpty ? AppLocalized("Room") : name
        return String(format: AppLocalized("Chat with %@"), resolved)
    }

    /// Room composer on the shared single-capsule geometry: `[+ | field | mic |
    /// send]` in text mode and a stacked inline voice panel above `[+ | mic |
    /// send]` in voice mode. Reuses the main chat's 76pt resting capsule,
    /// concentric inset, surface material, floating attachment panel, MicButton
    /// voice controls and send ellipse.
    private var composerBar: some View {
        let edgeToEdge = UIDevice.current.userInterfaceIdiom == .phone && horizontalSizeClass == .compact
        let raised = keyboard.isVisible
            || composerAttachmentPanel.keyboardReservation > 0
            || composerAttachmentPanel.keyboardExpected
        let insets = PsycheComposerGeometry.outerInsets(edgeToEdge: edgeToEdge, raised: raised)
        let showsTrailing = showsRoomTrailingControl
        let quick = PsycheMotion.resolved(PsycheMotion.quick, reduceMotion: reduceMotion)
        return VStack(spacing: 0) {
            if hasDraftAttachments {
                draftAttachmentStrip
            }
            if voiceInputActive {
                voiceComposerContent(showsTrailing: showsTrailing)
            } else {
                textComposerRow(showsTrailing: showsTrailing)
            }
        }
        .frame(maxWidth: .infinity)
        .contentShape(PsycheComposerGeometry.shape)
        .onTapGesture {
            guard !voiceInputActive else { return }
            composerAttachmentPanel.expectKeyboard()
            isComposerFocused = true
        }
        .modifier(ComposerSurface())
        // Measure the actual capsule (before the width cap and outer padding)
        // so the pull-up handle and glass sheet stay glued to it through
        // keyboard, voice, edit and attachment-grid changes.
        .composerPullUpSheetAnchor()
        .background { ComposerAttachmentAnchor(panel: composerAttachmentPanel, isSurface: true) }
        .frame(maxWidth: horizontalSizeClass == .regular ? 900 : nil)
        .padding(.horizontal, insets.leading)
        .padding(.top, PsycheSpacing.xs + ComposerPullUpSheetMetrics.reservedTopHeight)
        .padding(.bottom, insets.bottom)
        .animation(quick, value: voiceInputActive)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: raised)
    }

    /// Selected draft attachments above the input row, inside the capsule.
    private var draftAttachmentStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(alignment: .center, spacing: PsycheSpacing.xsPlus) {
                ForEach(draftAttachments.attachments) { attachment in
                    AttachmentChip(
                        attachment: attachment,
                        onRemove: { draftAttachments.remove(attachment) },
                        onPreview: { draftPreviewTarget = AttachmentPreviewTarget(id: attachment.id) }
                    )
                }
            }
            .padding(.horizontal, PsycheSpacing.lg)
            .padding(.top, PsycheSpacing.sm)
        }
    }

    private func textComposerRow(showsTrailing: Bool) -> some View {
        let push = PsycheMotion.resolved(
            Animation.spring(response: 0.36, dampingFraction: 0.68),
            reduceMotion: reduceMotion)
        let reveal = PsycheMotion.resolved(
            Animation.spring(response: 0.26, dampingFraction: 0.82),
            reduceMotion: reduceMotion)
        let hiddenShift = showsTrailing ? 0 : PsycheComposerGeometry.sendRevealShift
        return ComposerInputRowLayout(showsSend: showsTrailing) {
            attachmentGlyphButton
            TextField(roomComposerPlaceholder, text: $draftText, axis: .vertical)
                .font(PsycheTypography.bodyLarge)
                .foregroundStyle(PsycheColors.textPrimary)
                .lineLimit(1...5)
                .focused($isComposerFocused)
                .frame(maxWidth: .infinity, alignment: .leading)
            Color.clear.frame(width: 0, height: 0)
            micButtonContainer
                .offset(x: hiddenShift)
                .animation(push, value: showsTrailing)
            roomTrailingControl(shows: showsTrailing)
                .animation(reveal, value: showsTrailing)
        }
        .frame(maxWidth: .infinity)
    }

    private func voiceComposerContent(showsTrailing: Bool) -> some View {
        let push = PsycheMotion.resolved(
            Animation.spring(response: 0.36, dampingFraction: 0.68),
            reduceMotion: reduceMotion)
        let reveal = PsycheMotion.resolved(
            Animation.spring(response: 0.26, dampingFraction: 0.82),
            reduceMotion: reduceMotion)
        let hiddenShift = showsTrailing ? 0 : PsycheComposerGeometry.sendRevealShift
        return VStack(spacing: 0) {
            RoomVoiceComposerView(viewModel: voiceVM, inputText: $draftText)
            HStack(spacing: PsycheComposerGeometry.controlSpacing) {
                attachmentGlyphButton
                Spacer(minLength: 0)
                micButtonContainer
                    .offset(x: hiddenShift)
                    .animation(push, value: showsTrailing)
                roomTrailingControl(shows: showsTrailing)
                    .animation(reveal, value: showsTrailing)
            }
            .padding(.horizontal, PsycheComposerGeometry.horizontalPadding)
            .padding(.top, PsycheSpacing.xs)
            .padding(.bottom, PsycheComposerGeometry.horizontalPadding)
        }
    }

    /// Bare `+` opening the floating attachment panel. Rooms offer camera,
    /// photos and files; the main chat's slash-command list is chat-only, so
    /// the panel hides its Command row here.
    private var attachmentGlyphButton: some View {
        let menuExpanded = composerAttachmentPanel.keyboardGlyphExpanded
        let focus = composerFocusBinding
        let camera = $showRoomCamera
        let photos = $showRoomPhotoPicker
        let files = $showRoomDocumentPicker
        return Button {
            composerAttachmentPanel.toggle(focus: focus, actions: [.camera, .photos, .files]) { action in
                switch action {
                case .camera:
                    focus.wrappedValue = false
                    camera.wrappedValue = true
                case .photos:
                    focus.wrappedValue = false
                    photos.wrappedValue = true
                case .files:
                    focus.wrappedValue = false
                    files.wrappedValue = true
                case .commands:
                    break
                }
            }
        } label: {
            ComposerAttachmentGlyph(panel: composerAttachmentPanel)
                .foregroundStyle(PsycheColors.iconPrimary)
                .frame(width: PsycheMetrics.Composer.buttonVisualSize,
                       height: PsycheMetrics.Composer.buttonVisualSize)
                .contentShape(ComposerControlHitShape())
                .background { ComposerAttachmentAnchor(panel: composerAttachmentPanel) }
        }
        .buttonStyle(PsychePressableButtonStyle())
        .accessibilityLabel(menuExpanded ? Text("Close menu") : Text("Add attachment"))
    }

    private var micButtonContainer: some View {
        MicButton(
            speechManager: speechManager,
            inputFocused: composerFocusBinding,
            onTap: {
                let animation = PsycheMotion.resolved(
                    PsycheMotion.layout,
                    reduceMotion: UIAccessibility.isReduceMotionEnabled
                )
                if voiceInputActive {
                    // Keep the transcript: the composer mirrors it into
                    // `draftText`, so clearing here would drop the dictated text.
                    voiceVM.reset(clearTranscript: false)
                    withAnimation(animation) { voiceInputActive = false }
                } else {
                    voiceVM.setTranscript(draftText)
                    withAnimation(animation) { voiceInputActive = true }
                }
            },
            onCancelHoldDictation: { cancelled in
                guard !cancelled.isEmpty, draftText.hasSuffix(cancelled) else { return }
                draftText.removeLast(cancelled.count)
                lastRecognizedLength = 0
            },
            isVoiceActive: voiceInputActive
        )
    }

    /// Trailing send / busy / stop-round control on the shared theme ellipse.
    @ViewBuilder
    private func roomTrailingControl(shows: Bool) -> some View {
        Group {
            if isWaitingToSendVoice {
                ZStack {
                    Capsule().fill(PsycheColors.interactivePrimaryBg)
                    ProgressView()
                        .controlSize(.small)
                        .tint(PsycheColors.interactivePrimaryLabel)
                }
                .frame(
                    width: PsycheComposerGeometry.sendSize.width,
                    height: PsycheComposerGeometry.sendSize.height
                )
                .contentShape(ComposerControlHitShape())
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text("Transcribing, then sending…"))
            } else if showsRoomStopControl {
                Button {
                    orchestrator.stopRound(roomId: roomId)
                } label: {
                    ComposerSendIcon(icon: .stop)
                }
                .accessibilityLabel(Text("Stop Round"))
            } else {
                Button {
                    sendDraft()
                } label: {
                    ComposerSendIcon(icon: .arrowUp, enabled: canSendDraft)
                }
                .disabled(!canSendDraft)
                .accessibilityLabel(Text("Send Message"))
            }
        }
        .buttonStyle(PsychePressableButtonStyle())
        .opacity(shows ? 1 : 0)
        .scaleEffect(shows ? 1 : 0.72, anchor: .trailing)
        .allowsHitTesting(shows)
        .accessibilityHidden(!shows)
    }

    // MARK: - Actions & Helpers

    private func applyMentionCompletion(_ name: String) {
        guard let match = activeMentionMatch else { return }
        draftText.replaceSubrange(match.range, with: "@\(name) ")
        isComposerFocused = true
    }

    private func sendDraft() {
        guard canSendDraft, !isSubmittingDraft else { return }
        if voiceInputActive && (voiceVM.hasUntranscribedAudio || voiceVM.isFinishingForSend) {
            let relay = sendRelay
            voiceVM.finishCaptureForSend { ok in
                if ok { relay.submitAfterVoice?() }
            }
            return
        }
        submitDraft(afterVoice: false)
    }

    /// Second half of a deferred voice send: recognition has finished, so copy
    /// its transcript into the draft explicitly and submit once.
    private func submitAfterVoice() {
        guard voiceInputActive else { return }
        let transcript = voiceVM.transcript
        if !transcript.isEmpty, draftText != transcript {
            draftText = transcript
        }
        submitDraft(afterVoice: true)
    }

    private func submitDraft(afterVoice: Bool) {
        guard !isSubmittingDraft, !draftAttachments.hasLoadingAttachments else { return }
        if afterVoice {
            let transcript = voiceVM.transcript
            if !transcript.isEmpty, draftText != transcript {
                draftText = transcript
            }
        }
        let text = trimmedDraft
        let readyAttachments = draftAttachments.readyAttachments
        guard !text.isEmpty || !readyAttachments.isEmpty else { return }

        let allDrafts = draftAttachments.takeAllForSend()
        draftText = ""
        if speechManager.state == .recording {
            speechManager.stopRecording()
        }
        speechManager.recognizedText = ""
        lastRecognizedLength = 0
        if voiceInputActive {
            voiceVM.clearAndRearm()
        }
        isSubmittingDraft = true

        let roomId = self.roomId
        Task { @MainActor in
            let saved = await RoomDraftAttachmentImporter.persist(readyAttachments, roomId: roomId)
            RoomDraftAttachmentImporter.removeDraftFiles(allDrafts)
            isSubmittingDraft = false
            if text.isEmpty && saved.isEmpty {
                PsycheToast.show(
                    AppLocalized("Couldn't send attachments."),
                    duration: 2.4,
                    systemImage: "exclamationmark.triangle.fill"
                )
                return
            }
            // `sendHumanMessage` persists the human message and then awaits the
            // whole multi-bot round, so launch it in its own task instead of
            // holding `isSubmittingDraft` for the entire round. Capture only
            // the orchestrator, not this view, so the round never retains the
            // composer's state objects.
            let orchestrator = self.orchestrator
            Task { @MainActor in
                _ = await orchestrator.sendHumanMessage(roomId: roomId, text: text, attachments: saved)
            }
        }
    }

    private func submitText(_ text: String) {
        Task {
            _ = await orchestrator.sendHumanMessage(roomId: roomId, text: text)
        }
    }

    private enum Event: Equatable {
        case message(BotRoomMessage)
        case exchange(BotPeerExchange)

        var date: Date {
            switch self {
            case .message(let message): message.createdAt
            case .exchange(let exchange): exchange.createdAt
            }
        }
    }

    private struct RoomRow: Identifiable {
        let event: Event
        let neighbors: BubbleNeighbors
        let topSpacing: CGFloat
        var id: String {
            switch event {
            case .message(let message): message.id
            case .exchange(let exchange): "exchange:" + exchange.id
            }
        }
    }

    @ViewBuilder
    private func roomRow(_ row: RoomRow) -> some View {
        switch row.event {
        case .message(let message):
            BotRoomMessageRow(
                message: message,
                bot: message.senderKind == .bot ? botStore.bot(id: message.senderId) : nil,
                isWorking: message.id == roomRows.last?.id && activeSpeakerBot?.id == message.senderId,
                neighbors: row.neighbors
            )
            .padding(.top, row.topSpacing)
        case .exchange(let exchange):
            BotPeerSummary(exchange: exchange, perspectiveBotID: exchange.requesterBotId)
        }
    }

    private struct RoomSpeaker: Equatable {
        let kind: BotRoomMessageSenderKind
        let id: String
    }

    @MainActor
    private func reloadMessages() async {
        reloadGeneration &+= 1
        let generation = reloadGeneration
        let messages = await BotRoomStore.shared.messages(for: roomId, limit: 200)
        let exchanges = await ChatStore.shared.peerExchanges(roomId: roomId)
        guard generation == reloadGeneration, !Task.isCancelled else { return }
        hasLoadedMessages = true
        let oldest = messages.count >= 200 ? messages.first?.createdAt ?? .distantPast : .distantPast
        var events = messages.map(Event.message)
        events += exchanges.filter { !$0.messages.isEmpty && $0.createdAt >= oldest }.map(Event.exchange)
        events.sort { $0.date < $1.date }
        guard !roomRows.elementsEqual(events, by: { $0.event == $1 }) else { return }

        let groups = BubbleGroups(items: Array(events.indices)) { index -> RoomSpeaker? in
            guard case .message(let message) = events[index],
                  message.senderKind != .system, !message.text.isEmpty, message.attachments.isEmpty else { return nil }
            return RoomSpeaker(kind: message.senderKind, id: message.senderId)
        }
        roomRows = events.indices.map { index in
            let neighbors = groups.neighbors[index] ?? BubbleNeighbors()
            let gap = neighbors.above ? BotBubbleMetrics.joinedSpacing : PsycheSpacing.md
            return RoomRow(event: events[index], neighbors: neighbors, topSpacing: index == 0 ? 0 : gap)
        }
    }

    private func scrollToBottom(proxy: ScrollViewProxy, targetId: String?, animated: Bool = true) {
        guard let targetId else { return }
        if animated && !reduceMotion {
            withAnimation(.easeOut(duration: 0.22)) {
                proxy.scrollTo(targetId, anchor: .bottom)
            }
        } else {
            proxy.scrollTo(targetId, anchor: .bottom)
        }
    }
}

// MARK: - Message Row

private struct BotRoomMessageRow: View {
    let message: BotRoomMessage
    let bot: BotProfile?
    let isWorking: Bool
    let neighbors: BubbleNeighbors

    var body: some View {
        switch message.senderKind {
        case .person:
            humanBubble
        case .bot:
            botBubble
        case .system:
            systemNote
        }
    }

    private var humanBubble: some View {
        VStack(alignment: .trailing, spacing: PsycheSpacing.xs) {
            if !message.attachments.isEmpty {
                RoomMessageAttachmentsView(attachments: message.attachments)
            }
            if !message.text.isEmpty {
                BubbleTextLayout {
                    Text(verbatim: message.text)
                        .font(PsycheTypography.bodyLarge)
                        .foregroundStyle(.white)
                        .textSelection(.enabled)
                }
                .padding(.horizontal, UserMessageBubbleMetrics.horizontalPadding)
                .padding(.vertical, UserMessageBubbleMetrics.verticalPadding)
                .modifier(UserBubbleSurface(neighbors: neighbors))
            }
            if !neighbors.below {
                Text(verbatim: HomeMessageFormatting.relativeDateImpl(message.createdAt))
                    .font(PsycheTypography.labelSmall)
                    .foregroundStyle(PsycheColors.textTertiary)
                    .padding(.trailing, PsycheSpacing.xs)
            }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .padding(.leading, UserMessageBubbleMetrics.leading)
    }

    private var botBubble: some View {
        VStack(alignment: .leading, spacing: PsycheSpacing.xs) {
            if !neighbors.above {
                HStack(spacing: PsycheSpacing.xsPlus) {
                    Text(verbatim: bot?.name ?? message.senderName)
                        .font(PsycheTypography.labelLarge)
                        .foregroundStyle(PsycheColors.textPrimary)
                    Text(verbatim: HomeMessageFormatting.relativeDateImpl(message.createdAt))
                        .font(PsycheTypography.labelSmall)
                        .foregroundStyle(PsycheColors.textTertiary)
                }
                .lineLimit(1)
            }
            if !message.text.isEmpty {
                BubbleTextLayout {
                    markdownBody(message.text)
                        .font(PsycheTypography.bodyLarge)
                        .foregroundStyle(PsycheColors.textPrimary)
                        .textSelection(.enabled)
                }
                .padding(.horizontal, BotBubbleMetrics.horizontal)
                .padding(.vertical, BotBubbleMetrics.vertical)
                .frame(minHeight: BotBubbleMetrics.avatarSize)
                .background(PsycheColors.bgSecondary, in: ChatBubbleShape(neighbors: neighbors))
            }
            if !message.attachments.isEmpty {
                RoomMessageAttachmentsView(attachments: message.attachments, alignment: .leading)
            }
        }
        .modifier(BotBubbleColumn(neighbors: neighbors) {
            BloubAvatar(name: bot?.name ?? message.senderName, size: BotBubbleMetrics.avatarSize,
                        activity: isWorking ? .thinking : .idle, live: isWorking,
                        shape: bot?.flatShape, expression: bot?.flatExpression, hex: bot?.flatColor)
        })
    }

    private var systemNote: some View {
        Text(verbatim: message.text)
            .font(PsycheTypography.bodySmall)
            .foregroundStyle(PsycheColors.textSecondary)
            .multilineTextAlignment(.center)
            .padding(.horizontal, PsycheSpacing.md)
            .padding(.vertical, PsycheSpacing.xsPlus)
            .background(PsycheColors.bgSecondary.opacity(0.65), in: Capsule())
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.vertical, PsycheSpacing.xxs)
    }

    private func markdownBody(_ raw: String) -> Text {
        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .inlineOnlyPreservingWhitespace
        )
        if let attributed = try? AttributedString(markdown: raw, options: options) {
            return Text(attributed)
        }
        return Text(verbatim: raw)
    }
}

// MARK: - Room Settings Sheet

struct BotRoomSettingsSheet: View {
    let room: BotRoom
    let onDeleted: () -> Void

    private enum DefaultResponderChoice: Hashable {
        case auto
        case everyone
        case mentionOnly
        case member(String)
    }

    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var botStore = BotStore.shared
    @ObservedObject private var botRoomStore = BotRoomStore.shared

    @State private var name: String
    @State private var topic: String
    @State private var selectedBotIds: Set<String>
    @State private var responderChoice: DefaultResponderChoice
    @State private var turnsPerMember: Int
    @State private var initialAutoFallbackId: String?
    @State private var errorMessage: String?
    @State private var isSaving = false
    @State private var showDeleteConfirm = false

    init(room: BotRoom, onDeleted: @escaping () -> Void) {
        self.room = room
        self.onDeleted = onDeleted
        _name = State(initialValue: room.name)
        _topic = State(initialValue: room.topic)
        _selectedBotIds = State(initialValue: Set(room.memberBotIds))
        _turnsPerMember = State(initialValue: min(max(room.turnsPerMember, 1), 4))

        switch room.defaultResponder {
        case .auto(let fallbackBotId):
            _responderChoice = State(initialValue: .auto)
            _initialAutoFallbackId = State(initialValue: fallbackBotId)
        case .all:
            _responderChoice = State(initialValue: .everyone)
            _initialAutoFallbackId = State(initialValue: nil)
        case .none:
            _responderChoice = State(initialValue: .mentionOnly)
            _initialAutoFallbackId = State(initialValue: nil)
        case .member(let botId):
            _responderChoice = State(initialValue: room.memberBotIds.contains(botId) ? .member(botId) : .auto)
            _initialAutoFallbackId = State(initialValue: nil)
        }
    }

    // Order by saved membership, not the live check marks. Tapping a
    // member never moves it from under the user's finger.
    private var eligibleBots: [BotProfile] {
        let members = Set(room.memberBotIds)
        let current = room.memberBotIds.compactMap { botStore.bot(id: $0) }.filter { !$0.isPrivate }
        return current + botStore.bots.filter { !$0.isPrivate && !members.contains($0.id) }
    }

    private var selectedMemberBots: [BotProfile] {
        eligibleBots.filter { selectedBotIds.contains($0.id) }
    }

    private var resolvedDefaultResponder: BotRoomDefaultResponder {
        switch responderChoice {
        case .auto:
            if let fallback = initialAutoFallbackId, selectedMemberBots.contains(where: { $0.id == fallback }) {
                return .auto(fallbackBotId: fallback)
            }
            return .auto(fallbackBotId: nil)
        case .everyone:
            return .all
        case .mentionOnly:
            return .none
        case .member(let botId):
            return selectedMemberBots.contains { $0.id == botId } ? .member(botId: botId) : .auto(fallbackBotId: nil)
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 22) {
                    memberStrip
                    PsycheSettingsNovaSection("Room Details") {
                        TextField("Room name", text: $name)
                            .frame(minHeight: 54)
                        TextField("Topic (optional)", text: $topic, axis: .vertical)
                            .lineLimit(1...4)
                            .frame(minHeight: 54)
                    }
                    PsycheSettingsNovaSection("Conversation Behavior") {
                        LabeledContent("Default Responder") {
                            Picker("Default Responder", selection: $responderChoice) {
                                Text("Auto").tag(DefaultResponderChoice.auto)
                                Text("Everyone").tag(DefaultResponderChoice.everyone)
                                Text("Mention Only").tag(DefaultResponderChoice.mentionOnly)
                                ForEach(selectedMemberBots) { bot in
                                    Text(verbatim: "@\(bot.name)").tag(DefaultResponderChoice.member(bot.id))
                                }
                            }
                            .pickerStyle(.menu)
                            .labelsHidden()
                        }
                        .frame(minHeight: 54)
                        Stepper("Turns per Member: \(turnsPerMember)", value: $turnsPerMember, in: 1...4)
                            .frame(minHeight: 54)
                    }
                    if let errorMessage {
                        Text(verbatim: errorMessage)
                            .foregroundStyle(PsycheColors.statusErrorText)
                            .font(.footnote)
                    }
                    Button("Delete Room", role: .destructive) {
                        showDeleteConfirm = true
                    }
                    .frame(maxWidth: .infinity, minHeight: 54)
                    .psycheSettingsCapsulePill()
                }
                .padding(20)
            }
            .background(PsycheColors.bgCanvas)
            .scrollDismissesKeyboard(.immediately)
            .navigationTitle("Room Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        Task { await saveRoom() }
                    }
                    .accessibilityIdentifier("room.save")
                    .disabled(isSaving || selectedMemberBots.isEmpty ||
                              name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .alert("Delete Room?", isPresented: $showDeleteConfirm) {
                Button("Delete", role: .destructive) {
                    Task {
                        BotRoomOrchestrator.shared.stopRound(roomId: room.id)
                        await botRoomStore.deleteRoom(id: room.id)
                        dismiss()
                        onDeleted()
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This permanently deletes \"\(room.name)\" and its room messages.")
            }
        }
    }

    private var memberStrip: some View {
        ViewThatFits(in: .horizontal) {
            memberChoices.fixedSize(horizontal: true, vertical: false)
            ScrollView(.horizontal, showsIndicators: false) {
                memberChoices
            }
        }
        .frame(maxWidth: .infinity)
        .disabled(isSaving)
    }

    private var memberChoices: some View {
        HStack(alignment: .top, spacing: 10) {
            ForEach(eligibleBots) { bot in
                let selected = selectedBotIds.contains(bot.id)
                Button { toggleMembership(botId: bot.id) } label: {
                    VStack(spacing: 8) {
                        BloubAvatar(name: bot.name, size: 56, botID: bot.id, live: false)
                        Text(verbatim: bot.name)
                            .font(.subheadline.weight(.medium))
                            .lineLimit(1)
                            .foregroundStyle(PsycheColors.textPrimary)
                        PsycheIconView(selected ? .checkCircleFilled : .circle, size: 22)
                            .foregroundStyle(selected ? PsycheColors.textAccent : PsycheColors.textTertiary)
                    }
                    .frame(width: 80)
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(verbatim: bot.name))
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier("room.membership." + bot.id)
            }
        }
    }

    private func toggleMembership(botId: String) {
        errorMessage = nil
        if selectedBotIds.contains(botId) {
            selectedBotIds.remove(botId)
            if case .member(let selectedId) = responderChoice, selectedId == botId {
                responderChoice = .auto
            }
        } else {
            selectedBotIds.insert(botId)
        }
    }

    private func saveRoom() async {
        guard !isSaving else { return }
        isSaving = true
        defer { isSaving = false }
        errorMessage = nil

        var updated = botRoomStore.room(id: room.id) ?? room
        updated.name = name
        updated.topic = topic
        updated.memberBotIds = selectedMemberBots.map(\.id)
        updated.defaultResponder = resolvedDefaultResponder
        updated.turnsPerMember = turnsPerMember
        updated.holds = updated.holds.filter { updated.memberBotIds.contains($0.key) }

        let result = await botRoomStore.updateRoom(updated)
        switch result {
        case .success:
            dismiss()
        case .failure(let err):
            errorMessage = err.localizedDescription
        }
    }
}
