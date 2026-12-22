//
//  AIChatView+ComposerControls.swift
//  Psyche
//

import AVFoundation
import AVKit
import Combine
import GameController
import PhotosUI
import QuickLook
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import WebKit

extension AIChatView {
    func dismissChatKeyboard() {
        inputFocused = false
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    /// Whether the send ellipse must be shown: typed content, a ready attachment, a busy / stop / queue
    /// state, or voice input that still owes text (or is being sent).
    var showsComposerSendControl: Bool {
        if isWaitingToSendVoice || vm.isProcessing || composerExternalSendBusy { return true }
        if voiceInputActive && (voiceVM.hasUntranscribedAudio || voiceVM.isFinishingForSend) { return true }
        if !vm.inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return true }
        if vm.attachments.contains(where: { $0.loadState == .ready }) { return true }
        if vm.loadingVideoCount > 0 || !vm.pastedTexts.isEmpty { return true }
        return false
    }

    /// Fixed composer placeholder: "Chat with <bot name>".
    var composerPlaceholderText: String {
        let botName = (vm.activeBotProfile?.name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let soul = soulName.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = !botName.isEmpty ? botName : (!soul.isEmpty ? soul : AppLocalized("Bot"))
        return String(format: AppLocalized("Chat with %@"), name)
    }

    /// Bare `+` control at the leading edge of the unified capsule.
    private var attachmentGlyphButton: some View {
        let menuExpanded = composerAttachmentPanel.keyboardGlyphExpanded
        let focus = $inputFocused
        let camera = $showCamera
        let photos = $showPhotoPicker
        let files = $showDocumentPicker
        return Button {
            composerAttachmentPanel.toggle(focus: focus) { [vm] action in
                switch action {
                case .camera: focus.wrappedValue = false; camera.wrappedValue = true
                case .photos: focus.wrappedValue = false; photos.wrappedValue = true
                case .files: focus.wrappedValue = false; files.wrappedValue = true
                case .commands:
                    vm.showSlashMenuOverInput()
                    focus.wrappedValue = true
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

    /// Single-capsule row in text mode: `[+ | field | edit-exit | mic | send]`.
    func composerRow(showsSend: Bool) -> AnyView {
        let pushSpring = Animation.spring(response: 0.36, dampingFraction: 0.68)
        let push = PsycheMotion.resolved(pushSpring, reduceMotion: reduceMotion)
        let revealSpring = Animation.spring(response: 0.26, dampingFraction: 0.82)
        let reveal = PsycheMotion.resolved(revealSpring, reduceMotion: reduceMotion)
        let hiddenShift = showsSend ? 0 : PsycheComposerGeometry.sendRevealShift
        return AnyView(
            ComposerInputRowLayout(showsSend: showsSend) {
                attachmentGlyphButton
                textInputField
                composerCenterSlot
                    .offset(x: hiddenShift)
                    .animation(push, value: showsSend)
                micButtonContainer
                    .offset(x: hiddenShift)
                    .animation(push, value: showsSend)
                sendButton
                    .opacity(showsSend ? 1 : 0)
                    .scaleEffect(showsSend ? 1 : 0.55)
                    .animation(reveal, value: showsSend)
                    .allowsHitTesting(showsSend)
                    .accessibilityHidden(!showsSend)
            }
            .frame(maxWidth: .infinity)
            .overlay(alignment: .top) {
                if composerResizeEnabled { composerResizeHandle }
            }
        )
    }

    /// Center slot of the text row: "Exit Edit Mode" while editing a message.
    private var composerCenterSlot: some View {
        ZStack {
            Color.clear.frame(width: 0, height: 0)
            if vm.editingMessageIndex != nil {
                editExitButton
            }
        }
    }

    /// Voice / recording layout: full-width panel or waveform above a control row `[+ | read-aloud/edit |
    /// mic | send]` inside the same capsule.
    func stackedComposerRow(showsSend: Bool) -> AnyView {
        let push = PsycheMotion.resolved(
            Animation.spring(response: 0.36, dampingFraction: 0.68),
            reduceMotion: reduceMotion)
        let reveal = PsycheMotion.resolved(
            Animation.spring(response: 0.26, dampingFraction: 0.82),
            reduceMotion: reduceMotion)
        let hiddenShift = showsSend ? 0 : PsycheComposerGeometry.sendRevealShift
        return AnyView(
            VStack(spacing: 0) {
                voiceOrRecordingContent()
                HStack(spacing: PsycheComposerGeometry.controlSpacing) {
                    attachmentGlyphButton
                    Spacer(minLength: 0)
                    if vm.editingMessageIndex != nil {
                        editExitButton
                            .offset(x: hiddenShift)
                            .animation(push, value: showsSend)
                    } else if voiceInputActive {
                        readAloudToolbarToggle
                            .offset(x: hiddenShift)
                            .animation(push, value: showsSend)
                    }
                    micButtonContainer
                        .offset(x: hiddenShift)
                        .animation(push, value: showsSend)
                    sendButton
                        .opacity(showsSend ? 1 : 0)
                        .scaleEffect(showsSend ? 1 : 0.55)
                        .animation(reveal, value: showsSend)
                        .allowsHitTesting(showsSend)
                        .accessibilityHidden(!showsSend)
                }
                .padding(.horizontal, PsycheComposerGeometry.horizontalPadding)
                .padding(.top, PsycheSpacing.sm)
                .padding(.bottom, PsycheComposerGeometry.horizontalPadding)
            }
        )
    }

    /// Width occupied by the leading `+`, mic, send and their gaps inside the stacked control row (the
    /// "Read replies" capsule takes the remaining width).
    private static let readAloudRowFixedWidth: CGFloat =
        PsycheMetrics.Composer.buttonVisualSize * 2 + PsycheComposerGeometry.sendSize.width
        + PsycheMetrics.Composer.buttonSpacing * 4

    /// Free width below which the toggle drops its text and becomes icon-only.
    private static let readAloudLabelMinWidth: CGFloat = 130

    /// Whether the read-aloud toggle shows its text label.
    private var showReadAloudLabel: Bool {
        guard inputBottomRowWidth > 0 else { return true }
        return inputBottomRowWidth - Self.readAloudRowFixedWidth >= Self.readAloudLabelMinWidth
    }

    /// "Read replies aloud" toggle shown centered in the toolbar during voice input (TTS on/off).
    private var readAloudToolbarToggle: some View {
        let on = voiceOutput.isEnabled
        let muted = voiceOutput.isMuted
        return Button {
            dismissChatKeyboard()
            if on && !muted {
                voiceOutput.isMuted = true
            } else if on && muted {
                vm.speakEnabled = false
                VoiceOutputPreferences.isEnabled = false
            } else {
                voiceOutput.isMuted = false
                vm.speakEnabled = true
                VoiceOutputPreferences.isEnabled = true
            }
        } label: {
            HStack(spacing: PsycheSpacing.xs) {
                PsycheIconView(on && !muted ? .speaker : .speakerMuted, size: 13)
                    .frame(width: 16)
                    .accessibilityHidden(true)
                if showReadAloudLabel {
                    Text("Read replies", comment: "Voice TTS toggle (compact)")
                        .font(PsycheTypography.bodyMedium)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .layoutPriority(-1)
                        .transition(.opacity)
                }
            }
            .foregroundStyle(on ? PsycheCategoryTint.blue.color : PsycheColors.iconSecondary)
            .padding(.horizontal, showReadAloudLabel ? PsycheSpacing.smPlus : 0)
            .frame(minWidth: PsycheMetrics.Composer.buttonVisualSize, minHeight: PsycheMetrics.Composer.buttonVisualSize)
            .background(Capsule().fill(on ? PsycheColors.bgSecondary : PsycheColors.bgListIcon))
            .overlay {
                Capsule().strokeBorder(PsycheColors.borderListIcon, lineWidth: PsycheSpacing.px)
                    .allowsHitTesting(false)
            }
            .contentShape(ComposerControlHitShape())
        }
        .buttonStyle(PsychePressableButtonStyle())
        .accessibilityLabel(Text("Read replies", comment: "Voice TTS toggle (compact)"))
        .accessibilityValue(Text(
            on ? (muted
                    ? AppLocalized("On, muted", comment: "VoiceOver value for the read-replies toggle when enabled but muted")
                    : AppLocalized("On", comment: "VoiceOver value for the read-replies toggle when enabled"))
               : AppLocalized("Off", comment: "VoiceOver value for the read-replies toggle when disabled")
        ))
        .accessibilityHint(Text("Toggles reading replies aloud", comment: "VoiceOver hint for the read-replies toggle"))
    }

    /// "Exit Edit Mode" capsule shown while editing a past message.
    private var editExitButton: some View {
        Button {
            dismissChatKeyboard()
            vm.cancelEdit()
        } label: {
            Text("Exit Edit Mode", comment: "Cancel message editing")
                .font(PsycheTypography.labelMedium)
                .foregroundStyle(PsycheColors.textSecondary)
                .lineLimit(1)
                .padding(.horizontal, PsycheSpacing.smPlus)
                .frame(minHeight: PsycheMetrics.Composer.buttonVisualSize)
                .background {
                    RoundedRectangle(cornerRadius: PsycheRadius.pill, style: .continuous)
                        .fill(PsycheColors.interactiveSecondaryBg)
                }
                .contentShape(ComposerControlHitShape())
        }
    }

    /// Speech language badge shown only while recording.
    private var languageBadgeButton: some View {
        Button {
            dismissChatKeyboard()
            speechManager.showLanguagePicker = true
        } label: {
            Text(speechManager.languageLabel)
                .font(PsycheTypography.labelMedium)
                .modifier(ComposerSecondaryControlSurface())
        }
    }

    /// Mic button plus the attached language-picker sheet.
    private var micButtonContainer: some View {
        MicButton(speechManager: speechManager, inputFocused: $inputFocused, onTap: {
            let animation = PsycheMotion.resolved(PsycheMotion.layout, reduceMotion: UIAccessibility.isReduceMotionEnabled)
            if voiceInputActive {
                voiceVM.reset(clearTranscript: false)
                withAnimation(animation) { voiceInputActive = false }
            } else {
                vm.voiceUsedInComposition = true
                VoiceModePreference.shared.enteredFromText = true
                withAnimation(animation) { voiceInputActive = true }
            }
        }, onCancelHoldDictation: { cancelled in
            guard !cancelled.isEmpty, vm.inputText.hasSuffix(cancelled) else { return }
            vm.inputText.removeLast(cancelled.count)
            lastRecognizedLength = 0
        }, isVoiceActive: voiceInputActive)
    }

    /// Send / Enqueue / Stop circular button.
    private var sendButton: some View {
        ChatSendButton(vm: vm,
                       canSend: canSend,
                       canEnqueue: canEnqueue,
                       isWaitingToSendVoice: isWaitingToSendVoice,
                       onSend: { performSend() },
                       onEnqueue: { performEnqueue() },
                       onBusyChange: { composerExternalSendBusy = $0 })
    }

    /// The multi-line text field for text mode.
    private var textInputField: AnyView {
        MainStackHeadroom.note("chat-input")
        _ = returnKeyBehavior  // [T-send-longpress-return-mode] dependency, see declaration
        let field = PastableTextView(
            text: inputTextBinding,
            isFocused: $inputFocused,
            hasSelection: $inputHasSelection,
            isScrollable: $inputIsScrollable,
            isAtScrollBottom: $inputAtScrollBottom,
            placeholder: composerPlaceholderText,
            placeholderRotationEnabled: false,
            contextUsageHint: vm.contextUsageHint,
            onPasteImage: { [vm] image in vm.addImageAttachment(image) },
            onPasteFile: { [vm] url in vm.addFileAttachment(from: url) },
            onPasteLongText: { [vm] text in vm.stashPastedText(text) },
            onReturnKey: { [composerActions] in _ = composerActions.send(.returnKey) },
            onArrowUp: { [composerActions] in composerActions.send(.arrowUp) },
            onArrowDown: { [composerActions] in composerActions.send(.arrowDown) },
            onTab: { [composerActions] in composerActions.send(.tab) },
            onCaretChange: { [composerActions] caret in _ = composerActions.send(.caret(caret)) },
            onFocusIntent: { [composerAttachmentPanel] in composerAttachmentPanel.expectKeyboard() },
            onSelectionReplace: { before, after in
                Task.detached(priority: .utility) {
                    await VoiceCorrectionRecorder.shared.recordEdit(
                        before: before, after: after,
                        locale: "zh", source: "text_input")
                }
            },
            desiredCaret: vm.pendingCaret,
            maxHeightOverride: composerTextHeight,
            maxHeightCap: composerMaxTextHeight
        )
        return AnyView(composerFieldBody(field: field))
    }

    /// Wraps the text field with its (optional) fixed height and the unfocused tap shield.
    private func composerFieldBody(field: PastableTextView) -> some View {
        Group {
            if let height = composerTextHeight {
                field.frame(height: height)
            } else {
                field.fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay {
            if !inputFocused && !voiceInputActive && speechManager.state != .recording {
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture { inputFocused = true }
            }
        }
    }

    /// Content above the control row in voice / recording mode: the inline voice panel, or the live
    /// recording waveform + transcript.
    private func voiceOrRecordingContent() -> AnyView {
        MainStackHeadroom.note("chat-input")
        if voiceInputActive {
            return AnyView(
                InlineVoiceInputView(
                    viewModel: voiceVM,
                    inputText: inputTextBinding,
                    onPasteImage: { image in vm.addImageAttachment(image) },
                    onPasteFile: { url in vm.addFileAttachment(from: url) },
                    onPasteLongText: { text in vm.stashPastedText(text) },
                    conversationContext: {
                        voiceCorrectionContext(from: vm.messages,
                                               viewport: vm.captureViewportSnapshot?())
                    },
                    contextUsageHint: vm.contextUsageHint
                )
            )
        }
        let transcriptMaxHeight: CGFloat = 100
        let waveform = VStack(spacing: 6) {
            AudioWaveformView(levels: speechManager.audioLevels)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 8)
            if !speechManager.recognizedText.isEmpty {
                ScrollViewReader { proxy in
                    ScrollView(.vertical, showsIndicators: true) {
                        Text(speechManager.recognizedText)
                            .font(PsycheTypography.bodyMedium)
                            .foregroundStyle(PsycheColors.textSecondary)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: .infinity)
                            .background(GeometryReader { geo in
                                Color.clear.preference(key: TranscriptHeightKey.self, value: geo.size.height)
                            })
                            .id("transcriptTail")
                    }
                    .frame(height: min(max(transcriptHeight, 22), transcriptMaxHeight))
                    .onPreferenceChange(TranscriptHeightKey.self) { transcriptHeight = $0 }
                    .onReceive(speechManager.$recognizedText) { _ in
                        withAnimation(.linear(duration: 0.1)) {
                            proxy.scrollTo("transcriptTail", anchor: .bottom)
                        }
                    }
                }
            }
        }
        .padding(.horizontal, PsycheMetrics.Composer.paddingH)
        .padding(.top, PsycheSpacing.smPlus)
        return AnyView(waveform)
    }

    /// The grab affordance.
    private var composerResizeHandle: some View {
        Capsule()
            .fill(PsycheColors.iconSecondary.opacity(0.35))
            .frame(width: 36, height: 5)
            .padding(.top, 4)
            .contentShape(Rectangle().inset(by: -12))
            .onTapGesture(count: 2) { toggleComposerHeight() }
            .gesture(
                DragGesture(minimumDistance: 2)
                    .onChanged { value in composerDragOffset = -value.translation.height }
                    .onEnded { value in
                        let resolved = min(
                            max(currentComposerHeight - value.translation.height,
                                Self.composerDefaultHeight),
                            composerMaxHeight)
                        composerDragOffset = 0
                        persistComposerHeight(resolved)
                    }
            )
            .accessibilityLabel(AppLocalized("Resize input box"))
            .accessibilityHint(AppLocalized("Drag to resize, double tap to toggle"))
    }

    /// Double-tap: jump between the 50% cap and the default height.
    private func toggleComposerHeight() {
        let isExpanded = currentComposerHeight >= composerMaxHeight - 0.5
        withAnimation(.easeOut(duration: 0.2)) {
            persistComposerHeight(isExpanded ? Self.composerDefaultHeight : composerMaxHeight)
        }
    }

    /// Store a resolved composer height as a screen fraction.
    private func persistComposerHeight(_ height: CGFloat) {
        composerHeightFraction = height <= Self.composerDefaultHeight + 0.5
            ? 0
            : height / UIScreen.main.bounds.height
    }

    /// The composer's height right now, used as the drag's starting point.
    private var currentComposerHeight: CGFloat {
        composerHeightFraction > 0
            ? min(max(UIScreen.main.bounds.height * composerHeightFraction,
                      Self.composerDefaultHeight), composerMaxHeight)
            : Self.composerDefaultHeight
    }
}
