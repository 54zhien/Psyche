//
//  AIChatView+ComposerControls.swift
//  Psyche - chat page (AIChatView)
//
//  AIChatView, composer controls: the attachments "+" button, the bottom row
//  (slash, edit-exit, language badge, read-aloud toggle, mic, send), the input
//  field or voice waveform, and the iPad composer resize handle / height.
//
//  Map of the AIChatView files: AIChatView/AIChatView.swift.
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

    /// Whether the send ellipse must be shown: typed content, a ready
    /// attachment, a busy / stop / queue state, or voice input that still owes
    /// text (or is being sent). When false the control is hidden so the mic
    /// takes the trailing slot next to the field; typing reveals Send with a
    /// spring and slides the mic left to make room.
    var showsComposerSendControl: Bool {
        if isWaitingToSendVoice || vm.isProcessing || composerExternalSendBusy { return true }
        if voiceInputActive && (voiceVM.hasUntranscribedAudio || voiceVM.isFinishingForSend) { return true }
        if !vm.inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return true }
        if vm.attachments.contains(where: { $0.loadState == .ready }) { return true }
        if vm.loadingVideoCount > 0 || !vm.pastedTexts.isEmpty { return true }
        return false
    }

    /// Fixed composer placeholder: "Chat with <bot name>".
    ///
    /// Uses the active bot profile's name; when the chat has no bot profile it
    /// falls back to the Soul name (the default "Psyche" persona) and finally
    /// to the generic localized "Bot". The text view is told
    /// `placeholderRotationEnabled: false`, so this placeholder never cycles.
    var composerPlaceholderText: String {
        let botName = (vm.activeBotProfile?.name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let soul = soulName.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = !botName.isEmpty ? botName : (!soul.isEmpty ? soul : AppLocalized("Bot"))
        return String(format: AppLocalized("Chat with %@"), name)
    }

    /// Bare `+` control at the leading edge of the unified capsule. Keeps the
    /// floating attachment panel behavior (toggle, glyph rotation, anchor
    /// registration for the panel's source/morph origin).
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
    ///
    /// [T-composer-send-spring] The layout is static (no animatable layout, no
    /// container `.animation`): Send fades/scales IN PLACE in its final slot
    /// and the mic / edit-exit slots slide left with a single under-damped
    /// spring applied as `.offset`, so the mic overshoots left a touch and
    /// settles ("q弹"). Only transforms + opacity animate — TextKit never
    /// re-measures per frame, which is what removed the send-button jank.
    /// The field width snaps to each state in one layout pass.
    func composerRow(showsSend: Bool) -> AnyView {
        let pushSpring = Animation.spring(response: 0.36, dampingFraction: 0.68)
        let push = PsycheMotion.resolved(pushSpring, reduceMotion: reduceMotion)
        let revealSpring = Animation.spring(response: 0.26, dampingFraction: 0.82)
        let reveal = PsycheMotion.resolved(revealSpring, reduceMotion: reduceMotion)
        let hiddenShift = showsSend ? 0 : PsycheComposerGeometry.sendRevealShift
        return AnyView(
            ComposerInputRowLayout(showsSend: showsSend, expanded: composerExpanded) {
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
            .onChange(of: vm.inputText) { [expansion = $composerExpanded] value in
                if value.isEmpty { expansion.wrappedValue = false }
            }
            .overlay(alignment: .top) {
                if composerResizeEnabled { composerResizeHandle }
            }
        )
    }

    /// Center slot of the text row: "Exit Edit Mode" while editing a message.
    /// Empty (zero-size) otherwise so the field extends up to the mic.
    private var composerCenterSlot: some View {
        ZStack {
            Color.clear.frame(width: 0, height: 0)
            if vm.editingMessageIndex != nil {
                editExitButton
            }
        }
    }

    /// Voice / recording layout: full-width panel or waveform above a control
    /// row `[+ | read-aloud/edit | mic | send]` inside the same capsule.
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

    /// Width occupied by the leading `+`, mic, send and their gaps inside the
    /// stacked control row (the "Read replies" capsule takes the remaining
    /// width). Row: `[+ | Spacer | toggle | mic | send]` → two 32pt icons, the
    /// 68pt send ellipse and four 8pt gaps.
    private static let readAloudRowFixedWidth: CGFloat =
        PsycheMetrics.Composer.buttonVisualSize * 2 + PsycheComposerGeometry.sendSize.width
        + PsycheMetrics.Composer.buttonSpacing * 4

    /// Free width below which the toggle drops its text and becomes icon-only.
    ///
    /// Measured, not guessed. Capsule width is icon(16) + spacing(4) + text +
    /// padding(20); at `minimumScaleFactor(0.75)` the shipped translations need
    /// 86pt (zh-Hans) to 161pt (fil), with German at 141pt and English 105pt.
    ///
    /// 130pt is the point where a mid-length label still reads comfortably.
    /// It is deliberately BELOW the longest string's 161pt: the gate is on
    /// available width, and between 130pt and a given string's own need the
    /// scale factor absorbs the difference — so a long label degrades by
    /// shrinking (readable) before it degrades by vanishing. Only when the row
    /// drops under 130pt, where even a short label would be cramped against
    /// the mic and send buttons, does the text go entirely.
    private static let readAloudLabelMinWidth: CGFloat = 130

    /// Whether the read-aloud toggle shows its text label.
    ///
    /// Width-driven rather than size-class or locale driven: the failure is
    /// "this particular string does not fit in this particular row", and a
    /// size class says nothing about string length. A locale allow-list would
    /// have to be revisited on every new translation.
    private var showReadAloudLabel: Bool {
        // Before the first measurement, assume room. On every real device the
        // wide case is the common one, and a label that flickers in on the
        // second frame is worse than one that briefly overflows on a phone
        // narrow enough to be rare.
        guard inputBottomRowWidth > 0 else { return true }
        return inputBottomRowWidth - Self.readAloudRowFixedWidth >= Self.readAloudLabelMinWidth
    }

    /// "Read replies aloud" toggle shown centered in the toolbar during voice
    /// input (TTS on/off). Styled like the other secondary toolbar controls.
    private var readAloudToolbarToggle: some View {
        // Source of truth = vm.speakEnabled (also driven by the floating speaker's
        // tap-cycle / long-press-off), so this toggle reflects those changes too.
        // Three states, in lockstep with the global voice-output capsule:
        //  • disabled  (!isEnabled)        → gray, slashed speaker
        //  • muted     (isEnabled & muted) → accent, slashed speaker
        //  • active    (isEnabled & !muted)→ accent, wave speaker
        let on = voiceOutput.isEnabled
        let muted = voiceOutput.isMuted
        return Button {
            dismissChatKeyboard()
            if on && !muted {
                // Active → mute (temporary silence, capsule stays visible).
                voiceOutput.isMuted = true
            } else if on && muted {
                // Muted → fully off (capsule hides).
                vm.speakEnabled = false
                VoiceOutputPreferences.isEnabled = false
            } else {
                // Off → turn on (resume last speed, un-muted).
                voiceOutput.isMuted = false
                vm.speakEnabled = true
                VoiceOutputPreferences.isEnabled = true
            }
        } label: {
            HStack(spacing: PsycheSpacing.xs) {
                // Fixed-width icon slot so the size stays constant when the glyph
                // swaps between wave / slash.
                // [T-ios-voiceover-labels] The glyph only mirrors the on/off
                // state that the accessibilityValue below already announces,
                // and the row carries visible text — so it is pure decoration
                // for VoiceOver and would otherwise be read as
                // "speaker wave 2 fill".
                PsycheIconView(on && !muted ? .speaker : .speakerMuted, size: 13)
                    .frame(width: 16)
                    .accessibilityHidden(true)
                // Scale the label first and use the speaker alone in narrow panes.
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
        // [T-ios-de-voice-toolbar] Name the control explicitly. It used to be
        // named implicitly by the visible Text, which is exactly what the
        // icon-only fallback removes — and the glyph beside it is
        // `accessibilityHidden`, so without this the button would announce as
        // unnamed on a narrow screen. Stating it unconditionally keeps the name
        // identical in both layouts rather than having it appear and disappear.
        .accessibilityLabel(Text("Read replies", comment: "Voice TTS toggle (compact)"))
        // [T-ios-voiceover-labels] State goes in the VALUE, not the label:
        // folding "on"/"off" into the label would lose VoiceOver's own
        // "on/off" semantics and make the control's name change as it toggles.
        // Muted is a third state the glyph distinguishes visually, so it is
        // announced too rather than being flattened into "on".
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
                // Already in voice mode — the "T" button switches back to text.
                // [T-ios-voice-keyboard-text-carry] Keep the transcript: the
                // composer mirrors it, so clearing here would empty the input
                // box and lose the dictated text on the way back to keyboard.
                voiceVM.reset(clearTranscript: false)
                withAnimation(animation) { voiceInputActive = false }
            } else {
                // Mark the composition as voice-assisted (committed to the
                // "voice" input-mode preference only at send time). Switch the
                // composer into inline voice mode — the single voice entry point.
                vm.voiceUsedInComposition = true
                // Switching text→voice opens the panel expanded this one time;
                // afterwards it resumes the remembered expand/compact state.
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
    ///
    /// [T-ios-voiceover-labels] All three states are icon-only, and two of them
    /// (send / enqueue) use the SAME glyph, so without explicit labels
    /// VoiceOver reads "arrow up circle fill" for both and a blind user cannot
    /// tell what pressing it will do. Each branch therefore names its own
    /// action; the destructive one also carries a hint.
    /// [T-sub-agents-busy] Extracted into its own struct so it can observe
    /// `AgentJobRegistry` without adding another `@StateObject` to
    /// `AIChatView` — the same reason `SessionLockGateOverlay` was split out
    /// (this body's generic depth already blew iOS 26's metadata budget once).
    private var sendButton: some View {
        ChatSendButton(vm: vm,
                       canSend: canSend,
                       isWaitingToSendVoice: isWaitingToSendVoice,
                       onSend: { performSend() },
                       onBusyChange: { composerExternalSendBusy = $0 })
    }

    /// The multi-line text field for text mode. Its own `AnyView` erases the
    /// nested `PastableTextView` generic so SwiftUI's runtime type metadata
    /// decoder doesn't recurse past its stack limit (see crash 2026-04-17
    /// where `AIChatView.inputBar.getter` blew the stack via
    /// `__swift_instantiateConcreteTypeFromMangledNameV2`).
    private var textInputField: AnyView {
        // [T-ios-chat-body-stack-erase] Deepest app frame of the chat page's
        // body; record how much main-thread stack is left here (new lows only).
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
            // [T-ios-context-usage-hint] One request per finished turn; the
            // Coordinator debounces and shows it for a few seconds.
            contextUsageHint: vm.contextUsageHint,
            // [T-ios-crash-objectdestroy-composer-uaf] Every stored closure
            // below captures ONLY a class reference (`vm`, `composerActions`),
            // never this view. Passing `handleReturnKey` & co. (instance
            // methods) or reading `vm` through `self` put a whole AIChatView
            // copy into each closure context; when SwiftUI's graph teardown
            // released it, the stale copy was destroyed after its @State boxes
            // were gone — `objectdestroy.NNTm` under `destroy for
            // PastableTextView` (build 25, iOS 16.0.3 / 17.3.1).
            onPasteImage: { [vm] image in vm.addImageAttachment(image) },
            onPasteFile: { [vm] url in vm.addFileAttachment(from: url) },
            // [T-paste-placeholder] Long pasted text stays inline: the vm
            // stashes it and the composer inserts the returned `[pasted#N]`.
            onPasteLongText: { [vm] text in vm.stashPastedText(text) },
            onReturnKey: { [composerActions] in _ = composerActions.send(.returnKey) },
            onArrowUp: { [composerActions] in composerActions.send(.arrowUp) },
            onArrowDown: { [composerActions] in composerActions.send(.arrowDown) },
            onTab: { [composerActions] in composerActions.send(.tab) },
            onCaretChange: { [composerActions] caret in _ = composerActions.send(.caret(caret)) },
            // Capture only the panel object, never this view (same rule as the
            // closures above). Fired from textViewShouldBeginEditing, so the
            // raise starts with the tap rather than after the focus binding's
            // async sync.
            onFocusIntent: { [composerAttachmentPanel] in composerAttachmentPanel.expectKeyboard() },
            onSelectionReplace: { before, after in
                // [T-text-input-correction-source] Feed composer select-and-
                // replace edits into the SAME correction learner as voice
                // transcript fixes, tagged source=text_input. Fire-and-forget
                // off the keystroke path (design §12.2). The recorder applies
                // the phonetic-admission + consent gate, so a plain reword is
                // dropped and nothing is stored without opt-in. locale "zh" is
                // the only phonetic normalizer currently active; the composer
                // has no ASR language context, and a non-normalizable locale
                // would just be discarded downstream.
                Task.detached(priority: .utility) {
                    await VoiceCorrectionRecorder.shared.recordEdit(
                        before: before, after: after,
                        locale: "zh", source: "text_input")
                }
            },
            desiredCaret: vm.pendingCaret,
            // [T-ipad-composer-resize] Raise the text view's growth cap in
            // lockstep with the dragged frame, otherwise text would scroll at
            // 120pt inside a taller box and the extra space would be dead.
            maxHeightOverride: composerTextHeight,
            // [T-composer-zen-growth] Zen's editing cap: the capsule grows to
            // 46% of the space above the keyboard, then the text scrolls.
            maxHeightCap: composerMaxTextHeight,
            composerExpanded: composerExpanded,
            onExpand: { [expansion = $composerExpanded] in expansion.wrappedValue = true },
            sendSource: sendSource
        )
        return AnyView(composerFieldBody(field: field))
    }

    /// [T-ipad-composer-resize] Wraps the text field with its (optional) fixed
    /// height and the unfocused tap shield. The resize handle is attached to
    /// the row itself by `composerRow`.
    ///
    /// `.fixedSize(vertical:)` and an explicit `.frame(height:)` are mutually
    /// exclusive: fixedSize asks the view for its intrinsic height, which is
    /// exactly what we're overriding once the user has resized. So the two
    /// modes are separate branches rather than modifiers stacked on one view.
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
            // While unfocused, intercept taps (focus keyboard) above the UIKit
            // UITextView so a tap reliably raises the keyboard.
            if !inputFocused && !voiceInputActive && speechManager.state != .recording {
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture { inputFocused = true }
            }
        }
    }

    /// Content above the control row in voice / recording mode: the inline
    /// voice panel, or the live recording waveform + transcript.
    private func voiceOrRecordingContent() -> AnyView {
        // [T-ios-chat-body-stack-erase] Deepest app frame of the chat page's
        // body; record how much main-thread stack is left here (new lows only).
        MainStackHeadroom.note("chat-input")
        if voiceInputActive {
            return AnyView(
                // [voice-correction §6] Recent conversation turns, straight from the
                // already-loaded in-memory list (§12.1 forbids a DB query on this path),
                // budgeted by CorrectionContextBuilder.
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
                    // [T-ios-context-usage-hint] Same request the text composer
                    // gets; the voice panel renders it in its status line.
                    contextUsageHint: vm.contextUsageHint
                )
            )
        }
        // Transcript area grows with content up to a cap (~5 lines),
        // then scrolls internally. ScrollView is greedy in its scroll
        // axis, so we measure the Text's intrinsic height via a
        // GeometryReader preference and clamp the ScrollView frame to
        // min(measured, cap).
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

    /// The grab affordance. Dragging UP makes the composer taller, so the drag
    /// translation is negated. Double-tapping toggles between the two extremes.
    private var composerResizeHandle: some View {
        Capsule()
            .fill(PsycheColors.iconSecondary.opacity(0.35))
            .frame(width: 36, height: 5)
            .padding(.top, 4)
            .contentShape(Rectangle().inset(by: -12))  // enlarge the hit area
            // Order matters: the double-tap must be registered BEFORE the drag,
            // otherwise the drag (minimumDistance 2) claims the touch sequence
            // first and the second tap never forms.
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

    /// Double-tap: jump between the 50% cap and the default height. Anything
    /// short of the cap counts as "not expanded" and expands, so a partially
    /// dragged composer grows rather than collapsing unexpectedly.
    private func toggleComposerHeight() {
        let isExpanded = currentComposerHeight >= composerMaxHeight - 0.5
        withAnimation(.easeOut(duration: 0.2)) {
            persistComposerHeight(isExpanded ? Self.composerDefaultHeight : composerMaxHeight)
        }
    }

    /// Store a resolved composer height as a screen fraction. Collapsing to the
    /// default clears the preference entirely, so the composer returns to
    /// content-driven sizing rather than being pinned at the default.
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
