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
    var historyMessageId: String? = nil

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.colorScheme) private var scheme
    @Environment(\.displayScale) private var displayScale
    @Environment(\.dynamicTypeSize) private var typeSize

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
    @State private var jumpRequest = 0
    @State private var transcriptIndicator = ChatScrollIndicator.Source()
    @State private var awayFromBottom = false
    @State private var reloadGeneration = 0
    @State private var hasLoadedMessages = false
    @State private var loadedRoomMessages: [BotRoomMessage] = []
    @State private var hasOlderRoomMessages = false
    @State private var hasNewerRoomMessages = false
    @State private var isLoadingRoomPage = false
    @State private var historyTargetMissing = false
    @State private var draft = RoomMentionDraft()
    @State private var portraits: [String: UIImage] = [:]
    private var draftText: String {
        get { draft.text }
        nonmutating set { draft.text = newValue }
    }
    @State private var showSettingsSheet = false
    @AppStorage(PsycheUIOptions.key) private var intelligentUI = false
    @State private var replyComparison: RoomComparisonSelection?
    @State private var comparisonGroups: [String: [String]] = [:]
    @State private var showRoomCamera = false
    @State private var showRoomPhotoPicker = false
    @State private var showRoomDocumentPicker = false
    @State private var voiceInputActive = false
    @State private var lastRecognizedLength = 0
    @State private var isSubmittingDraft = false
    @State private var draftPreviewTarget: AttachmentPreviewTarget?
    @State private var sendRelay = RoomSendRelay()
    @State private var sendSource = ComposerSendSource()
    @State private var roomBottomOverlayHeight: CGFloat = 0
    @State private var isComposerFocused = false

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

    private var respondingMembers: [BotProfile] {
        var seen = Set<String>()
        var ids = [String]()
        if let speaker = orchestrator.activeSpeakerByRoom[roomId] { ids.append(speaker) }
        for item in room?.deliveries ?? [] where item.state == .queued || item.state == .running {
            ids.append(item.botId)
        }
        return ids.compactMap { id in
            guard seen.insert(id).inserted, let bot = botStore.bot(id: id), !bot.isPrivate else { return nil }
            return bot
        }
    }

    private var portraitRequest: RoomMention.PortraitRequest {
        .init(members: memberBots.map(RoomMention.init), dark: scheme == .dark,
              scale: displayScale, typeSize: typeSize)
    }

    private var activeMentionMatch: (range: NSRange, query: String)? {
        guard !voiceInputActive, let query = draft.query else { return nil }
        return (query.range, query.text)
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

    private struct TimelineStyle: Equatable {
        let members: [RoomMention]
        let portraits: [String: UIImage]
        let activeRow: String?
        let motion: BloubActivity
        let comparisons: [String: [String]]
    }

    private var speakerMotion: BloubActivity {
        orchestrator.speakerPhaseByRoom[roomId] ?? .thinking
    }

    @ViewBuilder
    private var roomTimeline: some View {
        if let room {
            if hasLoadedMessages && roomRows.isEmpty {
                ScrollView {
                    emptyRoomState(room: room)
                        .padding(.top, 68)
                        .padding(.bottom, timelineBottom)
                }
                .scrollDismissesKeyboard(.interactively)
            } else {
                let activeRow = activeSpeakerBot.flatMap { bot in
                    roomRows.last { row in
                        guard case .message(let message) = row.event else { return false }
                        return message.senderKind == .bot && message.senderId == bot.id
                    }?.id
                }
                let style = TimelineStyle(members: memberBots.map(RoomMention.init), portraits: portraits,
                                          activeRow: activeRow, motion: speakerMotion, comparisons: comparisonGroups)
                RoomTranscript(rows: roomRows, style: style, top: 70, bottom: timelineBottom,
                               jump: jumpRequest, indicator: transcriptIndicator, away: $awayFromBottom,
                               historyTarget: historyMessageId, onReachEdge: { older in
                    Task { await loadRoomPage(older: older) }
                }) { row in
                    roomRow(row, style: style)
                        .modifier(ChatTimeDivider(date: row.neighbors.separatorDate))
                        .padding(.horizontal, BotBubbleMetrics.rowMargin)
                }
                .id(roomId)
            }
        } else {
            Text("Room not found").foregroundStyle(PsycheColors.textSecondary)
        }
    }

    private var timelineBottom: CGFloat {
        roomBottomOverlayHeight + composerAttachmentPanel.keyboardReservation + 12
    }

    private var roomComposerHost: some View {
        bottomOverlayStack
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                if height > 0, abs(height - roomBottomOverlayHeight) > 0.5 { roomBottomOverlayHeight = height }
            }
            .background { ConversationBottomFade() }
            .padding(.bottom, composerAttachmentPanel.keyboardReservation)
    }

    private var roomJumpButton: some View {
        let compact = UIDevice.current.userInterfaceIdiom == .phone && horizontalSizeClass == .compact
        let raised = keyboard.isVisible || composerAttachmentPanel.keyboardReservation > 0
            || composerAttachmentPanel.keyboardExpected
        let insets = PsycheComposerGeometry.outerInsets(edgeToEdge: compact, raised: raised)
        return ConversationJumpButton(visible: awayFromBottom && !roomRows.isEmpty,
                                      action: jumpToLatestRoomMessage)
            .frame(width: 44, height: 44)
            .frame(maxWidth: horizontalSizeClass == .regular ? 900 : .infinity, alignment: .trailing)
            .padding(.horizontal, insets.leading)
            .padding(.bottom, roomBottomOverlayHeight + composerAttachmentPanel.keyboardReservation + 8)
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            roomTimeline.frame(maxWidth: .infinity, maxHeight: .infinity)
            roomComposerHost
        }
        .background(PsycheColors.bgCanvas.ignoresSafeArea())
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
        .overlay(alignment: .bottom) { roomJumpButton }
        .overlay(alignment: .top) {
            roomHeader.background { ChatHeaderFade() }
        }
        .overlay {
            ChatScrollIndicator(source: transcriptIndicator)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .toolbar(.hidden, for: .navigationBar)
        .task(id: portraitRequest) {
            let request = portraitRequest
            var images: [String: UIImage] = [:]
            let size = ceil(UIFont.preferredFont(forTextStyle: .body).lineHeight) + 2
            for member in request.members {
                let image = await member.portrait(dark: request.dark, scale: request.scale, size: size)
                guard !Task.isCancelled else { return }
                images[member.id] = image
            }
            portraits = images
            draft.refreshPortraits(images, dark: request.dark)
        }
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
        .sheet(item: $replyComparison) { selection in
            RoomReplyComparisonView(
                candidates: comparisonCandidates, initialIDs: selection.ids,
                canFollowUp: canDraftFollowUp, onFollowUp: appendComparisonFollowUp
            )
        }
        .onChange(of: intelligentUI) { _ in refreshComparisonGroups(loadedRoomMessages) }
        .onChange(of: orchestrator.roomReplyLinkRevision) { _ in refreshComparisonGroups(loadedRoomMessages) }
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
            sendSource.cancel()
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
        .alert(AppLocalized("Message unavailable"), isPresented: $historyTargetMissing) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(AppLocalized("This message may have been deleted. The latest messages are shown."))
        }
        .onReceive(NotificationCenter.default.publisher(for: .botHandoffsDidChange)
            .merge(with: NotificationCenter.default.publisher(for: .botRoomsDidChange))
            .throttle(for: .milliseconds(60), scheduler: RunLoop.main, latest: true)) { _ in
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
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier("room.title")

            if intelligentUI && comparisonCandidates.count >= 2 {
                Button { replyComparison = RoomComparisonSelection(ids: []) } label: {
                    Image(systemName: "square.split.2x1")
                        .frame(width: 44, height: 44)
                        .contentShape(Circle())
                }
                .modifier(PsycheFloatingGlassSurface(shape: Circle(), interactive: true))
                .accessibilityLabel(Text("Compare answers"))
            }

            Button(action: openRoomSettings) {
                PsycheIconView(.sliders, size: PsycheIconMetrics.action)
                    .frame(width: 44, height: 44)
                    .contentShape(Circle())
            }
            .modifier(PsycheFloatingGlassSurface(shape: Circle(), interactive: true))
            .disabled(room == nil)
            .accessibilityLabel(Text("Room Settings"))
            .accessibilityIdentifier("room.settings")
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
                    insertMention(nil)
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
                            mention: firstBot
                        )
                    }
                }
            }

            Spacer(minLength: PsycheSpacing.xxl)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, PsycheSpacing.lg)
    }

    private func quickStarterButton(title: String, prompt: String? = nil, mention: BotProfile? = nil) -> some View {
        Button {
            if let prompt {
                submitText(prompt)
            } else if let mention {
                insertMention(mention)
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
                        activity: activeSpeakerBot?.id == bot.id ? speakerMotion : .idle,
                        live: activeSpeakerBot?.id == bot.id,
                        shape: bot.flatShape, expression: bot.flatExpression, hex: bot.flatColor
                    )
                    .modifier(RoomAvatarMention(member: bot, insert: insertMention))
                    .zIndex(Double(index))
                }
            }
        }
    }

    // MARK: - Bottom Overlay (Live Speaker, @Mention Strip, Composer)

    private var bottomOverlayStack: some View {
        VStack(spacing: PsycheSpacing.sm) {
            roomApprovalBanners
            if let room, room.deliveries.contains(where: \.needsAttention) || (!isRoundActive && !room.deliveries.isEmpty) {
                RoomDeliveryBanner(room: room)
                    .padding(.horizontal, PsycheSpacing.lg)
            }

            if isRoundActive {
                RoomReplyIndicator(participants: respondingMembers, speakerID: activeSpeakerBot?.id)
                    .padding(.horizontal, PsycheSpacing.lg)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }

            if activeMentionMatch != nil, showEveryoneMentionChip || !matchingMentionBots.isEmpty {
                mentionAutocompleteStrip
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }

            composerBar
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

    private var mentionAutocompleteStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: PsycheSpacing.sm) {
                if showEveryoneMentionChip {
                    Button {
                        insertMention(nil)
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
                        insertMention(bot)
                    } label: {
                        HStack(spacing: PsycheSpacing.xsPlus) {
                            BloubAvatar(name: bot.name, size: 18, botID: bot.id)
                            Text(verbatim: bot.name)
                                .font(PsycheTypography.labelMedium)
                                .foregroundStyle(Color(uiColor: RoomMention(bot).ink(onDark: scheme == .dark)))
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
        .background { ComposerAttachmentAnchor(panel: composerAttachmentPanel, isSurface: true) }
        .frame(maxWidth: horizontalSizeClass == .regular ? 900 : nil)
        .padding(.horizontal, insets.leading)
        .padding(.top, PsycheSpacing.xs)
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
                        onPreview: { draftPreviewTarget = AttachmentPreviewTarget(id: attachment.id) },
                        sendSource: sendSource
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
            RoomMentionField(draft: $draft, focused: $isComposerFocused, placeholder: roomComposerPlaceholder,
                             members: memberBots.map(RoomMention.init), portraits: portraits)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background { ComposerSendOrigin(source: sendSource) }
                .overlay(alignment: .leading) {
                    if draft.content.length == 0 {
                        Text(verbatim: roomComposerPlaceholder)
                            .font(PsycheTypography.bodyLarge)
                            .foregroundStyle(Color(uiColor: .placeholderText))
                            .lineLimit(1)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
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
            RoomVoiceComposerView(viewModel: voiceVM, inputText: $draft.text)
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

    private func insertMention(_ bot: BotProfile?) {
        guard !isWaitingToSendVoice else { return }
        if let bot, !memberBots.contains(where: { $0.id == bot.id }) { return }
        if voiceInputActive {
            voiceVM.reset(clearTranscript: false)
            voiceInputActive = false
        }
        draft.insert(bot.map {
            RoomMentionAttachment(RoomMention($0), portrait: portraits[$0.id], dark: scheme == .dark)
        })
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

        let outgoing = sendSource.capture(text: text, files: readyAttachments.map(\.id))
        let messageID = UUID().uuidString
        let submittedDraft = draft
        let allDrafts = draftAttachments.takeAllForSend()
        let addressedIDs = draft.addressedIDs(members: memberBots.map(RoomMention.init))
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
            defer { isSubmittingDraft = false }
            var saved: [BotRoomAttachment] = []
            do {
                saved = try await RoomDraftAttachmentImporter.persist(allDrafts, roomId: roomId)
                outgoing?.register(messageID: messageID)
                guard await orchestrator.sendHumanMessage(roomId: roomId, text: text, attachments: saved,
                                                           addressedBotIds: addressedIDs, messageID: messageID) else {
                    throw RoomSubmissionError()
                }
                RoomDraftAttachmentImporter.removeDraftFiles(allDrafts)
            } catch {
                outgoing?.finish()
                BotRoomAttachmentStorage.removeFiles(saved)
                draftAttachments.restoreUnsent(allDrafts)
                let combined = NSMutableAttributedString(attributedString: submittedDraft.content)
                if draft.content.length > 0 {
                    combined.append(NSAttributedString(string: "\n"))
                    combined.append(draft.content)
                }
                draft.read(combined, selection: NSRange(location: combined.length, length: 0))
                PsycheToast.show(error.localizedDescription, duration: 3, systemImage: "exclamationmark.triangle.fill")
            }
        }
    }

    private struct RoomSubmissionError: LocalizedError {
        var errorDescription: String? { AppLocalized("Couldn't save the message. Your draft was kept.") }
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

    private struct RoomRow: Identifiable, Equatable {
        let event: Event
        let neighbors: BubbleNeighbors
        var id: String {
            switch event {
            case .message(let message): message.id
            case .exchange(let exchange): "exchange:" + exchange.id
            }
        }
    }

    @ViewBuilder
    private func roomRow(_ row: RoomRow, style: TimelineStyle) -> some View {
        switch row.event {
        case .message(let message):
            VStack(alignment: .leading, spacing: 4) {
                BotRoomMessageRow(
                    message: message,
                    bot: message.senderKind == .bot ? botStore.bot(id: message.senderId) : nil,
                    activity: style.activeRow == message.id ? style.motion : .idle,
                    neighbors: row.neighbors,
                    members: style.members, portraits: style.portraits,
                    insertMention: insertMention
                )
                if intelligentUI, let ids = style.comparisons[message.id] {
                    let allowed = Set(comparisonCandidates.map(\.id))
                    let visible = ids.filter { allowed.contains($0) }
                    if visible.count >= 2 {
                        Button {
                            replyComparison = RoomComparisonSelection(ids: visible)
                        } label: {
                            Label(String(format: AppLocalized("Compare %lld answers"), visible.count), systemImage: "square.split.2x1")
                                .font(.subheadline.weight(.semibold))
                        }
                        .buttonStyle(.bordered)
                        .padding(.leading, BotBubbleMetrics.avatarSize + PsycheSpacing.sm)
                    }
                }
            }
            .padding(.top, row.neighbors.topSpacing(regular: PsycheSpacing.md))
            .background {
                if message.id == historyMessageId {
                    RoundedRectangle(cornerRadius: 14).fill(Color.yellow.opacity(0.13))
                }
            }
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
        let messages: [BotRoomMessage]
        if !hasLoadedMessages, let target = historyMessageId {
            if let page = await ChatStore.shared.roomHistoryPage(roomId: roomId, containing: target) {
                messages = page
            } else {
                historyTargetMissing = true
                messages = await BotRoomStore.shared.messages(for: roomId, limit: 200)
            }
        } else if (hasNewerRoomMessages || awayFromBottom), let first = loadedRoomMessages.first,
                  let page = await ChatStore.shared.roomHistoryPage(roomId: roomId, containing: first.id,
                                                                    limit: max(200, loadedRoomMessages.count)) {
            messages = page
        } else {
            messages = await BotRoomStore.shared.messages(for: roomId, limit: max(200, loadedRoomMessages.count))
        }
        let older = if let first = messages.first {
            !(await ChatStore.shared.roomHistoryPage(roomId: roomId, before: first.id, limit: 1) ?? []).isEmpty
        } else { false }
        let newer = if let last = messages.last {
            !(await ChatStore.shared.roomHistoryPage(roomId: roomId, after: last.id, limit: 1) ?? []).isEmpty
        } else { false }
        let exchanges = await ChatStore.shared.peerExchanges(roomId: roomId)
        guard generation == reloadGeneration, !Task.isCancelled else { return }
        hasLoadedMessages = true
        loadedRoomMessages = messages
        hasOlderRoomMessages = older
        hasNewerRoomMessages = newer
        renderRoomMessages(messages, exchanges: exchanges)
    }

    @MainActor
    private func jumpToLatestRoomMessage() {
        guard hasNewerRoomMessages, let cursor = loadedRoomMessages.last?.id else {
            jumpRequest &+= 1
            return
        }
        // A search can open far behind the latest page. Extend that same
        // timeline before starting the scroll so the visible anchor survives.
        let generation = reloadGeneration
        Task { @MainActor in
            var tail = [BotRoomMessage]()
            var last = cursor
            repeat {
                guard let next = await ChatStore.shared.roomHistoryPage(roomId: roomId, after: last, limit: 500),
                      let final = next.last, !Task.isCancelled else { break }
                tail.append(contentsOf: next)
                last = final.id
                if next.count < 500 { break }
            } while generation == reloadGeneration
            let exchanges = await ChatStore.shared.peerExchanges(roomId: roomId)
            guard generation == reloadGeneration, !Task.isCancelled else { return }
            let existing = Set(loadedRoomMessages.map(\.id))
            loadedRoomMessages += tail.filter { !existing.contains($0.id) }
            hasNewerRoomMessages = false
            renderRoomMessages(loadedRoomMessages, exchanges: exchanges)
            jumpRequest &+= 1
        }
    }

    @MainActor
    private func loadRoomPage(older: Bool) async {
        guard !isLoadingRoomPage, older ? hasOlderRoomMessages : hasNewerRoomMessages,
              let cursor = (older ? loadedRoomMessages.first : loadedRoomMessages.last)?.id else { return }
        isLoadingRoomPage = true
        defer { isLoadingRoomPage = false }
        let generation = reloadGeneration
        let page = if older {
            await ChatStore.shared.roomHistoryPage(roomId: roomId, before: cursor)
        } else {
            await ChatStore.shared.roomHistoryPage(roomId: roomId, after: cursor)
        }
        let exchanges = await ChatStore.shared.peerExchanges(roomId: roomId)
        guard generation == reloadGeneration, !Task.isCancelled else { return }
        guard let page, !page.isEmpty else {
            if older { hasOlderRoomMessages = false } else { hasNewerRoomMessages = false }
            return
        }
        let existing = Set(loadedRoomMessages.map(\.id))
        let unique = page.filter { !existing.contains($0.id) }
        loadedRoomMessages = older ? unique + loadedRoomMessages : loadedRoomMessages + unique
        if older { hasOlderRoomMessages = page.count >= 200 }
        else { hasNewerRoomMessages = page.count >= 200 }
        renderRoomMessages(loadedRoomMessages, exchanges: exchanges)
    }

    @MainActor
    private func renderRoomMessages(_ messages: [BotRoomMessage], exchanges: [BotPeerExchange]) {
        refreshComparisonGroups(messages)
        let oldest = hasOlderRoomMessages ? messages.first?.createdAt ?? .distantPast : .distantPast
        var events = messages.map(Event.message)
        let newest = hasNewerRoomMessages ? messages.last?.createdAt ?? .distantFuture : .distantFuture
        events += exchanges.filter { !$0.messages.isEmpty && $0.createdAt >= oldest && $0.createdAt <= newest }.map(Event.exchange)
        // Preserve storage order for equal timestamps.
        events = events.enumerated().sorted {
            if $0.element.date == $1.element.date { return $0.offset < $1.offset }
            return $0.element.date < $1.element.date
        }.map(\.element)
        guard !roomRows.elementsEqual(events, by: { $0.event == $1 }) else { return }

        if let last = events.last, case .message(let message) = last,
           message.senderKind == .person, message.id != roomRows.last?.id,
           !awayFromBottom, !hasNewerRoomMessages { jumpRequest &+= 1 }

        let groups = BubbleGroups(items: Array(events.indices), time: { index in
            switch events[index] {
            case .message(let message): return (message.createdAt, message.senderKind == .bot)
            case .exchange(let exchange): return (exchange.createdAt, false)
            }
        }) { index -> RoomSpeaker? in
            guard case .message(let message) = events[index],
                  message.senderKind != .system, !message.text.isEmpty, message.attachments.isEmpty else { return nil }
            return RoomSpeaker(kind: message.senderKind, id: message.senderId)
        }
        roomRows = events.indices.map { index in
            let neighbors = groups.neighbors[index] ?? BubbleNeighbors()
            return RoomRow(event: events[index], neighbors: neighbors)
        }
    }

    private var comparisonCandidates: [BotRoomMessage] {
        loadedRoomMessages.filter { message in
            guard message.roomId == roomId, message.senderKind == .bot,
                  !message.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  let bot = botStore.bot(id: message.senderId) else { return false }
            return !bot.isPrivate
        }
    }

    @MainActor
    private func refreshComparisonGroups(_ messages: [BotRoomMessage]) {
        guard intelligentUI else {
            if !comparisonGroups.isEmpty { comparisonGroups = [:] }
            return
        }
        let local = messages.filter { $0.roomId == roomId }
        let links = BotRoomReplyLinks.shared.links(roomId: roomId, messageIds: local.map(\.id))
        let items = local.map {
            RoomReplyComparison.Item(id: $0.id, senderId: $0.senderId,
                                     isPerson: $0.senderKind == .person, isBot: $0.senderKind == .bot)
        }
        let groups = RoomReplyComparison.groups(items: items, links: links)
        if groups != comparisonGroups { comparisonGroups = groups }
    }

    @MainActor
    private func canDraftFollowUp(_ message: BotRoomMessage) -> Bool {
        guard message.roomId == roomId, !voiceInputActive, !isWaitingToSendVoice,
              let bot = botStore.bot(id: message.senderId), !bot.isPrivate else { return false }
        return memberBots.contains(where: { $0.id == bot.id })
    }

    @MainActor
    private func appendComparisonFollowUp(for message: BotRoomMessage) {
        guard canDraftFollowUp(message), let bot = botStore.bot(id: message.senderId) else { return }
        draft.appendComparisonPrompt(
            RoomMentionAttachment(RoomMention(bot), portrait: portraits[bot.id], dark: scheme == .dark),
            text: AppLocalized("Please expand on your previous answer.")
        )
        isComposerFocused = true
    }


}

// MARK: - Message Row

private struct BotRoomMessageRow: View {
    let message: BotRoomMessage
    let bot: BotProfile?
    let activity: BloubActivity
    let neighbors: BubbleNeighbors
    let members: [RoomMention]
    let portraits: [String: UIImage]
    let insertMention: (BotProfile?) -> Void
    @Environment(\.colorScheme) private var scheme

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
                RoomMessageAttachmentsView(attachments: message.attachments, messageID: message.id)
            }
            if !message.text.isEmpty {
                BubbleTextLayout {
                    humanText
                        .font(PsycheTypography.bodyLarge)
                        .foregroundStyle(.white)
                        .textSelection(.enabled)
                }
                .padding(.horizontal, UserMessageBubbleMetrics.horizontalPadding)
                .padding(.vertical, UserMessageBubbleMetrics.verticalPadding)
                .modifier(UserBubbleSurface(neighbors: neighbors))
                .sendDestination(message.id, part: .text)
            }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .padding(.leading, UserMessageBubbleMetrics.leading)
    }

    private var botBubble: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let time = neighbors.botTime {
                BotMessageHeading(name: bot?.name ?? message.senderName, date: time)
            }
            if !message.text.isEmpty {
                PsycheUIResponse(text: message.text, scope: "room:\(message.roomId):\(message.id)") { fallbackText in
                    RoomMarkdownView(text: fallbackText, members: members,
                                     mentionedIDs: message.mentionedBotIds, portraits: portraits)
                }
                .padding(.horizontal, BotBubbleMetrics.horizontal)
                .padding(.vertical, BotBubbleMetrics.outerVertical)
                .frame(minHeight: BotBubbleMetrics.avatarSize)
                .background(PsycheColors.bgSecondary, in: ChatBubbleShape(neighbors: neighbors))
            }
            if !message.attachments.isEmpty {
                RoomMessageAttachmentsView(attachments: message.attachments, alignment: .leading)
                    .padding(.top, message.text.isEmpty ? 0 : PsycheSpacing.xs)
            }
        }
        .modifier(BotBubbleColumn(neighbors: neighbors) {
            BloubAvatar(name: bot?.name ?? message.senderName, size: BotBubbleMetrics.avatarSize,
                        activity: activity, live: activity != .idle,
                        shape: bot?.flatShape, expression: bot?.flatExpression, hex: bot?.flatColor)
                .modifier(RoomAvatarMention(member: members.contains { $0.id == bot?.id } ? bot : nil,
                                            insert: insertMention))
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

    private var humanText: Text {
        guard message.text.contains("@") || message.text.contains("＠") else {
            return Text(verbatim: message.text)
        }
        let body = AttributedString(message.text)
        let string = String(body.characters)
        let roster = members.filter { message.mentionedBotIds.isEmpty || message.mentionedBotIds.contains($0.id) }
        let hits = BotMentionBoundary.matches(in: string, members: roster.map(\.rosterMember))
        guard !hits.isEmpty else { return Text(body) }
        var cursor = body.startIndex
        var result = Text("")
        var unusedIDs = message.mentionedBotIds
        for hit in hits {
            guard let range = Range(NSRange(hit.range, in: string), in: body),
                  let id = unusedIDs.first(where: { id in hit.members.contains { $0.id == id } })
                      ?? hit.members.first?.id,
                  let member = roster.first(where: { $0.id == id }) else { continue }
            unusedIDs.removeAll { $0 == id }
            result = result + Text(AttributedString(body[cursor..<range.lowerBound]))
            if let portrait = portraits[id] {
                result = result + Text(Image(uiImage: portrait).renderingMode(.original)).baselineOffset(-5)
            } else {
                result = result + Text(verbatim: "@")
            }
            let dark = message.senderKind == .person || scheme == .dark
            result = result + Text(verbatim: member.name).fontWeight(.semibold)
                .foregroundColor(Color(uiColor: member.ink(onDark: dark)))
            cursor = range.upperBound
        }
        return result + Text(AttributedString(body[cursor...]))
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
    @State private var showingCandidates = false
    @State private var pendingMembers: Set<String> = []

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

    // Keep persisted order, then append newly selected members in roster order.
    private var eligibleBots: [BotProfile] {
        let members = Set(room.memberBotIds)
        let current = room.memberBotIds.compactMap { botStore.bot(id: $0) }.filter { !$0.isPrivate }
        return current + botStore.bots.filter { !$0.isPrivate && !members.contains($0.id) }
    }

    private var selectedMemberBots: [BotProfile] {
        eligibleBots.filter { selectedBotIds.contains($0.id) }
    }

    private var availableBots: [BotProfile] {
        botStore.bots.filter { !$0.isPrivate && !selectedBotIds.contains($0.id) }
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
                        Stepper("Discussion limit per Bot: \(turnsPerMember)", value: $turnsPerMember, in: 1...4)
                            .frame(minHeight: 54)
                        Text("Ordinary messages get one reply per Bot. Ask for a discussion to use more turns.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .padding(.vertical, 8)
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
            .sheet(isPresented: $showingCandidates) { addMembersSheet }
            .alert("Delete Room?", isPresented: $showDeleteConfirm) {
                Button("Delete", role: .destructive) {
                    Task {
                        guard await botRoomStore.deleteRoom(id: room.id) else {
                            errorMessage = AppLocalized("Couldn't delete the room.")
                            return
                        }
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
            HStack(alignment: .top, spacing: 10) {
                memberChoices
                addMembersButton
            }.fixedSize(horizontal: true, vertical: false)
            HStack(alignment: .top, spacing: 10) {
                ScrollView(.horizontal, showsIndicators: false) {
                    memberChoices.padding(.trailing, 24)
                }
                .mask {
                    HStack(spacing: 0) {
                        Color.black
                        LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                            .frame(width: 28)
                    }
                }
                addMembersButton
            }
        }
        .frame(maxWidth: .infinity)
        .disabled(isSaving)
    }

    private var addMembersButton: some View {
        Button {
            pendingMembers = []
            showingCandidates = true
        } label: {
            VStack(spacing: 8) {
                PsycheIconView(.plus, size: 24)
                    .frame(width: 56, height: 56)
                    .background(PsycheColors.bgSecondary, in: Circle())
                Text("Add Bots").font(.subheadline.weight(.medium)).lineLimit(1)
            }
            .frame(width: 80).padding(.vertical, 4)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("room.members.add")
    }

    private var memberChoices: some View {
        HStack(alignment: .top, spacing: 10) {
            ForEach(selectedMemberBots) { bot in
                Button {
                    errorMessage = nil
                    selectedBotIds.remove(bot.id)
                    if case .member(let id) = responderChoice, id == bot.id { responderChoice = .auto }
                } label: {
                    VStack(spacing: 8) {
                        BloubAvatar(name: bot.name, size: 56, botID: bot.id, live: false)
                            .overlay(alignment: .bottomTrailing) {
                                PsycheIconView(.minusCircleFilled, size: 18)
                                    .foregroundStyle(PsycheColors.textSecondary)
                                    .background(PsycheColors.bgCanvas, in: Circle())
                            }
                        Text(verbatim: bot.name)
                            .font(.subheadline.weight(.medium))
                            .lineLimit(1)
                            .foregroundStyle(PsycheColors.textPrimary)
                    }
                    .frame(width: 80)
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(verbatim: bot.name))
                .accessibilityHint(Text("Remove from room"))
                .accessibilityAddTraits(.isSelected)
                .accessibilityIdentifier("room.membership." + bot.id)
            }
        }
    }

    private var addMembersSheet: some View {
        NavigationStack {
            List {
                if availableBots.isEmpty {
                    Text("No other Bots available").foregroundStyle(PsycheColors.textSecondary)
                }
                ForEach(availableBots) { bot in
                    let selected = pendingMembers.contains(bot.id)
                    Button {
                        if selected { pendingMembers.remove(bot.id) }
                        else { pendingMembers.insert(bot.id) }
                    } label: {
                        HStack(spacing: 12) {
                            BloubAvatar(name: bot.name, size: 40, botID: bot.id, live: false)
                            Text(verbatim: bot.name).foregroundStyle(PsycheColors.textPrimary)
                            Spacer()
                            PsycheIconView(selected ? .checkCircleFilled : .circle, size: 22)
                                .foregroundStyle(selected ? PsycheColors.textAccent : PsycheColors.textTertiary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .accessibilityIdentifier("room.candidate." + bot.id)
                }
            }
            .navigationTitle("Add Bots")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { showingCandidates = false }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") {
                        selectedBotIds.formUnion(availableBots.map(\.id).filter { pendingMembers.contains($0) })
                        errorMessage = nil
                        showingCandidates = false
                    }
                    .disabled(pendingMembers.isEmpty)
                    .accessibilityIdentifier("room.members.confirm")
                }
            }
        }
        .presentationDetents([.medium, .large])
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

        let result = await botRoomStore.updateRoom(updated, expectedMembers: room.memberBotIds)
        switch result {
        case .success:
            dismiss()
        case .failure(let err):
            errorMessage = err.localizedDescription
        }
    }
}
