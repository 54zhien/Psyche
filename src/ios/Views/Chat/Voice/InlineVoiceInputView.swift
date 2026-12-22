import SwiftUI
import UIKit

// MARK: - Inline voice input (replaces the text field in the input bar)

struct InlineVoiceInputView: View {
    @ObservedObject var viewModel: VoiceInputViewModel
    /// Mirrors the recognized text into the composer's input binding.
    @Binding var inputText: String
    var onPasteImage: ((UIImage) -> Void)?
    var onPasteFile: ((URL) -> Void)?
    /// Long pasted text → vm stash, returns the `[pasted#N]` literal to append to the transcript.
    var onPasteLongText: ((String) -> String?)?
    /// [voice-correction §6] Supplies the current conversation's recent turns as the third correction
    /// signal.
    var conversationContext: (() -> ConversationContext)?
    /// The composer's context-window usage request (AIChatViewModel.contextUsageHint), handed down from
    /// AIChatView.
    var contextUsageHint: ContextUsageHint? = nil
    /// The hint currently on the status line, or nil for the normal label.
    @State private var voiceUsageHint: ContextUsageHint? = nil
    /// Last hint generation this panel acted on, so re-renders carrying the same request are no-ops.
    @State private var voiceUsageHintGeneration = 0
    /// Tear down voice mode (X button / done).

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @FocusState private var editFocused: Bool

    private var panelLayoutAnimation: Animation? {
        PsycheMotion.resolved(PsycheMotion.layout, reduceMotion: reduceMotion)
    }

    private var voiceAppearanceAnimation: Animation? {
        PsycheMotion.resolved(PsycheMotion.house, reduceMotion: reduceMotion)
    }

    private var showsRecognitionStatus: Bool {
        guard !viewModel.isEditingTranscript, !viewModel.permissionDenied, viewModel.startError == nil else { return false }
        return viewModel.isFinishingForSend || showCancelIcon || viewModel.state == .processing
    }
    /// Last global frame this panel reported - read by the keyboard/lifecycle log lines so position is
    /// visible at event edges.
    @State private var lastPanelFrame: CGRect = .zero
    /// Resolved currently-active engine + its group, refreshed when the user switches via the selector.
    @State private var activeModelLabel: String = ""
    @State private var activeGroupName: String? = nil
    @State private var showModelSelector = false

    @State private var isCorrecting = false
    /// One-time opt-in prompt for correction data collection, shown on the FIRST tap of the AI-correction
    /// button (T-voice-correction-collection-consent).
    @State private var showCollectionConsentPrompt = false
    @ObservedObject private var voiceSelection = VoiceSelectionStore.shared
    /// Measured intrinsic height of the transcript text, so the panel can grow with content and then scroll
    /// once it hits the 60%-screen cap.
    @State private var transcriptContentHeight: CGFloat = 0
    /// Live scroll-boundary state of the transcript ScrollView (either mode).
    @StateObject private var transcriptScroll = TranscriptScrollState()
    /// True between a real panel-drag's onChanged and its onEnded.
    @State private var panelDragInFlight = false

    /// Two display modes: • compact - only the mic button + active-ASR chip, no hints (~92pt). • expand -
    /// full status + controls + reserved transcript space (~200pt).
    @ObservedObject private var voiceMode = VoiceModePreference.shared
    private var expanded: Bool {
        get { voiceMode.expanded }
        nonmutating set { voiceMode.expanded = newValue }
    }

    /// Compact height - only ~20pt taller than the single-line text composer.
    private static let compactHeight: CGFloat = 92
    /// Expanded height WITHOUT any transcript (status + mic + chip + spacing + padding).
    private static let expandedBaseHeight: CGFloat = 148
    /// Compact mic diameter (the expanded layout uses a larger focal mic).
    private static let compactMic: CGFloat = 60
    private static let expandedMic: CGFloat = 72

    /// Row spacing of the expanded VStack.
    private static let expandedStackSpacing: CGFloat = 6

    /// Ceiling on the status→controls Spacer.
    private static let expandedStatusSlack: CGFloat = 4

    private var micDiameter: CGFloat { expanded ? Self.expandedMic : Self.compactMic }

    /// Force the current first responder down.
    private static func releaseKeyboardResponder(reason: String) {
        DispatchQueue.main.async {
            let window = UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .flatMap(\.windows)
                .first(where: \.isKeyWindow)
            let hadResponder = window?.endEditing(true) ?? false
            VoiceLog.log("[voice-edit] releaseKeyboardResponder(\(reason)) endEditing=\(hadResponder)")
        }
    }

    /// Hard ceiling: the whole panel may not exceed 60% of the screen height.
    private var maxPanelHeight: CGFloat { UIScreen.main.bounds.height * 0.6 }

    /// Tallest the transcript band may grow before it starts scrolling.
    private var transcriptMaxHeight: CGFloat {
        max(40, maxPanelHeight - Self.expandedBaseHeight - Self.expandedChromeOverhead)
    }

    /// Chrome that lives INSIDE the panel's `.frame.
    private static let expandedChromeOverhead: CGFloat = 8 * 2 + expandedStackSpacing

    /// Minimum band height.
    private static let transcriptMinHeight: CGFloat = 28

    /// Visible transcript band height = content height, clamped to the cap.
    private var transcriptBandHeight: CGFloat {
        guard viewModel.isEditingTranscript || !viewModel.transcript.isEmpty else { return 0 }
        return min(max(transcriptContentHeight, Self.transcriptMinHeight), transcriptMaxHeight)
    }

    /// Should the panel's drag gesture step aside and let the transcript ScrollView have the touch?
    private var panelDragAbsorbedByScroll: Bool {
        transcriptScroll.isScrollable && !transcriptScroll.atTop
    }

    /// Effective panel height per mode.
    private var effectiveHeight: CGFloat {
        guard expanded else { return Self.compactHeight }
        let band = transcriptBandHeight
        return min(maxPanelHeight, Self.expandedBaseHeight + (band > 0 ? band + Self.expandedChromeOverhead : 0))
    }

    var body: some View {
        Group {
            if expanded {
                expandedBody
                    .transition(.identity)
            } else {
                compactBody
                    .transition(.identity)
            }
        }
        .padding(.horizontal, PsycheMetrics.Composer.paddingH)
        .padding(.vertical, PsycheSpacing.sm)
        .frame(maxWidth: .infinity)
        .frame(height: effectiveHeight)
        .background(
            Color.clear
                .contentShape(Rectangle())
                .contextMenu {
                    if UIPasteboard.general.hasImages, onPasteImage != nil {
                        Button {
                            guard let images = UIPasteboard.general.images else { return }
                            for image in images { onPasteImage?(image) }
                            VoiceLog.log("voice panel paste: \(images.count) image(s)")
                        } label: {
                            PsycheLabel("Paste Image", icon: .photos)
                        }
                    }
                    if UIPasteboard.general.hasStrings {
                        Button {
                            guard var text = UIPasteboard.general.string, !text.isEmpty else { return }
                            if PastePlaceholder.isLong(text), let onPasteLongText {
                                let chars = text.count
                                if let placeholder = onPasteLongText(text) {
                                    VoiceLog.log("voice panel paste: long text (\(chars) chars) → \(placeholder)")
                                    text = placeholder
                                } else {
                                    VoiceLog.log("voice panel paste: huge text (\(chars) chars) → file attachment, transcript unchanged")
                                    return
                                }
                            }
                            let base = viewModel.transcript
                            let joined = base.isEmpty ? text : (base + text)
                            viewModel.setTranscript(joined)
                            if !expanded {
                                VoiceLog.log("paste → expand")
                                withAnimation(panelLayoutAnimation) { expanded = true }
                            }
                            VoiceLog.log("voice panel paste: +\(text.count) chars")
                        } label: {
                            PsycheLabel("Paste", icon: .copy)
                        }
                    }
                }
        )
        .overlay(alignment: .topLeading) {
            expandCollapseButton
                .padding(.top, 10)
                .padding(.leading, 12)
        }
        .overlay(alignment: .topTrailing) {
            voiceCorrectionOrLanguageMenu
                .padding(.top, 10)
                .padding(.trailing, 12)
        }
        .modifier(PanelDragGestureModifier(
            isEditing: viewModel.isEditingTranscript,
            absorbedByScroll: panelDragAbsorbedByScroll,
            onDragChanged: {
                panelDragInFlight = true
            },
            onDragEnded: { value in
                let began = panelDragInFlight
                panelDragInFlight = false

                let dy = value.translation.height
                guard abs(dy) > 18, abs(value.translation.width) < 110 else { return }
                guard began else { return }
                if transcriptScroll.shouldAbsorbDrag(dy: dy) {
                    VoiceLog.log("[voice-gesture] panel drag absorbed by transcript scroll (dy=\(Int(dy)))")
                    return
                }
                if dy > 0 {
                    if expanded {
                        VoiceLog.log("drag down → collapse")
                        withAnimation(panelLayoutAnimation) { expanded = false }
                    }
                } else {
                    if !expanded {
                        VoiceLog.log("drag up → expand")
                        withAnimation(panelLayoutAnimation) { expanded = true }
                    }
                }
            }
        ))
        .animation(panelLayoutAnimation, value: expanded)
        .transaction { transaction in
            if reduceMotion { transaction.disablesAnimations = true }
        }
        .background(
            GeometryReader { geo in
                Color.clear
                    .onAppear {
                        let f = geo.frame(in: .global)
                        lastPanelFrame = f
                        VoiceLog.log("[panel-layout] frame y=\(Int(f.minY))…\(Int(f.maxY)) x=\(Int(f.minX))…\(Int(f.maxX)) w=\(Int(f.width)) h=\(Int(f.height)) expanded=\(expanded)")
                    }
                    .onChange(of: geo.frame(in: .global)) { f in
                        lastPanelFrame = f
                        VoiceLog.log("[panel-layout] frame y=\(Int(f.minY))…\(Int(f.maxY)) x=\(Int(f.minX))…\(Int(f.maxX)) w=\(Int(f.width)) h=\(Int(f.height)) expanded=\(expanded)")
                    }
            }
        )
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { note in
            let f = (note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect) ?? .zero
            VoiceLog.log("[voice-kbd] willShow end=\(Int(f.minY))h\(Int(f.height)) editing=\(viewModel.isEditingTranscript) focused=\(editFocused) panelY=\(Int(lastPanelFrame.minY))…\(Int(lastPanelFrame.maxY))")
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidShowNotification)) { note in
            let f = (note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect) ?? .zero
            VoiceLog.log("[voice-kbd] didShow end=\(Int(f.minY))h\(Int(f.height)) editing=\(viewModel.isEditingTranscript) focused=\(editFocused) panelY=\(Int(lastPanelFrame.minY))…\(Int(lastPanelFrame.maxY))")
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            VoiceLog.log("[voice-kbd] willHide editing=\(viewModel.isEditingTranscript) focused=\(editFocused) panelY=\(Int(lastPanelFrame.minY))…\(Int(lastPanelFrame.maxY))")
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidHideNotification)) { _ in
            VoiceLog.log("[voice-kbd] didHide editing=\(viewModel.isEditingTranscript) focused=\(editFocused) panelY=\(Int(lastPanelFrame.minY))…\(Int(lastPanelFrame.maxY))")
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
            VoiceLog.log("[voice-lifecycle] willResignActive panelY=\(Int(lastPanelFrame.minY))…\(Int(lastPanelFrame.maxY)) h=\(Int(lastPanelFrame.height)) editing=\(viewModel.isEditingTranscript) focused=\(editFocused)")
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in
            VoiceLog.log("[voice-lifecycle] didEnterBackground panelY=\(Int(lastPanelFrame.minY))…\(Int(lastPanelFrame.maxY)) h=\(Int(lastPanelFrame.height)) editing=\(viewModel.isEditingTranscript) focused=\(editFocused)")
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)) { _ in
            VoiceLog.log("[voice-lifecycle] willEnterForeground panelY=\(Int(lastPanelFrame.minY))…\(Int(lastPanelFrame.maxY)) h=\(Int(lastPanelFrame.height)) editing=\(viewModel.isEditingTranscript) focused=\(editFocused)")
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            VoiceLog.log("[voice-lifecycle] didBecomeActive panelY=\(Int(lastPanelFrame.minY))…\(Int(lastPanelFrame.maxY)) h=\(Int(lastPanelFrame.height)) editing=\(viewModel.isEditingTranscript) focused=\(editFocused)")
        }
        #if DEBUG
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("PsycheDebugVoiceMicTap"))) { _ in
            VoiceLog.log("[debug-bridge] mic tap via debug.voice.panel")
            if showCancelIcon {
                viewModel.cancelTranscription()
            } else {
                viewModel.handleMainButtonTap()
            }
        }
        #endif
        .onAppear {
            VoiceLog.log("[panel-lifecycle] onAppear expanded=\(expanded) transcript=\(viewModel.transcript.count)ch state=\(viewModel.state) effectiveH=\(Int(effectiveHeight))")
            viewModel.accumulate = true
            refreshActiveLabels()
            VoiceCorrectionEngine.warmUp()
            viewModel.setTranscript(inputText)
            if voiceMode.enteredFromText {
                voiceMode.enteredFromText = false
                VoiceLog.log("enteredFromText → expand")
                expanded = true
            }
            viewModel.prepare()
        }
        .onDisappear {
            VoiceLog.log("[panel-lifecycle] onDisappear expanded=\(expanded) transcript=\(viewModel.transcript.count)ch state=\(viewModel.state)")
            if editFocused {
                editFocused = false
                Self.releaseKeyboardResponder(reason: "panel-disappear")
            }
            viewModel.stopListening()
        }
        .onChange(of: viewModel.isEditingTranscript) { isEditing in
            let wasFocused = editFocused
            VoiceLog.log("[voice-edit] isEditingTranscript→\(isEditing) editFocused=\(wasFocused)")
            guard !isEditing else { return }
            editFocused = false
            guard wasFocused else { return }
            Self.releaseKeyboardResponder(reason: "end-editing")
        }
        .onChange(of: inputText) { newValue in
            if viewModel.transcript != newValue {
                viewModel.setTranscript(newValue)
                VoiceLog.log("external input → transcript sync: \"\(newValue.prefix(40))\"")
                if !expanded, !newValue.isEmpty {
                    VoiceLog.log("external input → expand (text=\(newValue.count) chars)")
                    withAnimation(panelLayoutAnimation) { expanded = true }
                }
            }
        }
        .onChange(of: viewModel.transcript) { newValue in
            if inputText != newValue {
                inputText = newValue
                VoiceLog.log("filled input field (no auto-send): \"\(newValue)\"")
            }
            if !expanded, !newValue.isEmpty {
                VoiceLog.log("transcript change → expand (text=\(newValue.count) chars)")
                withAnimation(panelLayoutAnimation) { expanded = true }
            }
        }
        .alert(
            AppLocalized("Transcription failed"),
            isPresented: Binding(
                get: { viewModel.retryPrompt != nil },
                set: { _ in }
            ),
            presenting: viewModel.retryPrompt
        ) { _ in
            Button(AppLocalized("Retry")) { viewModel.retryFailedUtterance() }
            Button(AppLocalized("Discard"), role: .destructive) { viewModel.discardFailedUtterance() }
        } message: { failed in
            Text(AppLocalized("\(Int(failed.seconds.rounded())) seconds of speech could not be transcribed (\(failed.reason)). Try again?"))
        }
        .onChange(of: viewModel.collapseAfterSendToken) { _ in
            VoiceLog.log("collapseAfterSendToken → collapse to compact")
            DispatchQueue.main.async {
                withAnimation(panelLayoutAnimation) { expanded = false }
            }
        }
        .onChange(of: voiceSelection.inputEntryId) { _ in
            refreshActiveLabels()
            viewModel.refreshInputProvider()
        }
        .sheet(isPresented: $showModelSelector) {
            NavigationStack {
                UnifiedModelPicker(config: .voiceInput())
            }
        }
    }

    private func refreshActiveLabels() {
        activeModelLabel = VoiceProviderResolver.inputModelLabel(includeInstance: false)
        activeGroupName = VoiceProviderResolver.inputGroupName()
    }

    // MARK: - Compact mode (just the centered mic, no hints / no chip)

    private var compactBody: some View {
        VStack(spacing: 6) {
            if showsRecognitionStatus {
                statusLineText
                    .font(PsycheTypography.bodySmall)
                    .foregroundStyle(PsycheColors.textSecondary)
                    .lineLimit(1)
            } else if !viewModel.transcript.isEmpty {
                Text("… \(viewModel.transcript.count) chars …", comment: "Compact voice buffered char count")
                    .font(PsycheTypography.labelSmall)
                    .foregroundStyle(PsycheColors.textSecondary)
                    .lineLimit(1)
            }
            micButtonWithSwitch
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Expanded mode (full status + controls + transcript space)

    private var expandedBody: some View {
        VStack(spacing: Self.expandedStackSpacing) {
            if viewModel.isEditingTranscript || !viewModel.transcript.isEmpty {
                transcriptArea
                    .frame(height: transcriptBandHeight)
            }

            HStack(spacing: 8) {
                statusLineText
                    .font(PsycheTypography.bodyMedium)
                    .foregroundStyle(PsycheColors.textSecondary)
                    .lineLimit(1)
                if viewModel.isEditingTranscript {
                    Button {
                        viewModel.endEditing(resume: false)
                    } label: {
                        Text("Exit", comment: "Exit transcript editing")
                            .font(PsycheTypography.labelMedium)
                            .foregroundStyle(PsycheColors.textSecondary)
                            .padding(.horizontal, PsycheSpacing.smPlus)
                            .padding(.vertical, PsycheSpacing.xs)
                            .background(Capsule().fill(PsycheColors.interactiveSecondaryBg))
                    }
                    .buttonStyle(.plain)
                }
            }
            .task(id: contextUsageHint?.generation) {
                guard let hint = contextUsageHint,
                      hint.generation != voiceUsageHintGeneration else { return }
                voiceUsageHintGeneration = hint.generation
                try? await Task.sleep(nanoseconds: UInt64(Self.usageHintDebounce * 1_000_000_000))
                guard !Task.isCancelled else { return }
                withAnimation(voiceAppearanceAnimation) { voiceUsageHint = hint }
                try? await Task.sleep(nanoseconds: UInt64(Self.usageHintDuration * 1_000_000_000))
                guard !Task.isCancelled, voiceUsageHint?.generation == hint.generation else { return }
                withAnimation(voiceAppearanceAnimation) { voiceUsageHint = nil }
            }
            .onChange(of: viewModel.state) { newState in
                if newState == .recording, voiceUsageHint != nil {
                    withAnimation(voiceAppearanceAnimation) { voiceUsageHint = nil }
                }
            }
            .animation(voiceAppearanceAnimation, value: viewModel.state)
            .animation(voiceAppearanceAnimation, value: viewModel.isEditingTranscript)

            Spacer(minLength: 0)
                .frame(maxHeight: Self.expandedStatusSlack)

            if let error = viewModel.transcribeError {
                HStack(spacing: 5) {
                    PsycheIconView(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(PsycheColors.statusWarningText)
                    Text(error)
                        .font(PsycheTypography.labelSmall)
                        .foregroundStyle(PsycheColors.textPrimary)
                        .lineLimit(2)
                        .multilineTextAlignment(.center)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
                .background(Capsule().fill(PsycheColors.statusWarningBg))
                .transition(.opacity)
            }

            ZStack {
                micButtonWithSwitch
                if !viewModel.transcript.isEmpty && !viewModel.isASRStalled {
                    HStack {
                        Spacer()
                        VoiceDeleteButton(
                            onDeleteOne: { viewModel.deleteLastCharacter() },
                            onClearAll: { viewModel.clearTranscript() },
                            isEmpty: { viewModel.transcript.isEmpty }
                        )
                        .padding(.trailing, max(0, (micDiameter / 2) - 6))
                    }
                    .frame(maxWidth: .infinity)
                    .transition(.opacity)
                }
            }
            // Cross-fade the swap (the pill animates on the same flag).
            .animation(.easeInOut(duration: 0.2), value: viewModel.isASRStalled)

            modelChip
        }
        .padding(.top, 6)
    }

    /// Compact↔expand toggle.
    private var expandCollapseButton: some View {
        Button {
            withAnimation(panelLayoutAnimation) { expanded.toggle() }
        } label: {
            PsycheIconView(systemName: expanded ? "chevron.down" : "chevron.up", size: 14, fallbackWeight: .semibold)
                .modifier(ComposerSecondaryControlSurface())
        }
        .accessibilityLabel(expanded
            ? Text("Collapse voice panel", comment: "Voice panel collapse")
            : Text("Expand voice panel", comment: "Voice panel expand"))
    }

    // MARK: - Transcript area (display ↔ editable)

    @ViewBuilder
    private var transcriptArea: some View {
        Group {
        if viewModel.isEditingTranscript {
            TextField("", text: Binding(
                get: { viewModel.transcript },
                set: { viewModel.setTranscript($0); inputText = $0 }
            ), axis: .vertical)
                .focused($editFocused)
                .font(PsycheTypography.bodyLarge)
                .multilineTextAlignment(.center)
                .foregroundStyle(PsycheColors.textPrimary)
                .onAppear { editFocused = true }
                .toolbar {
                    ToolbarItemGroup(placement: .keyboard) {
                        Spacer()
                        Button {
                            viewModel.endEditing(resume: false)
                        } label: {
                            Text("Done", comment: "Finish transcript editing")
                                .font(PsycheTypography.titleMedium)
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .background(TranscriptScrollProbe(state: transcriptScroll).frame(width: 0, height: 0))
        } else {
            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: true) {
                    Text(viewModel.transcript)
                        .font(PsycheTypography.bodyLarge)
                        .foregroundStyle(PsycheColors.textPrimary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity)
                        .background(GeometryReader { geo in
                            Color.clear.preference(key: TranscriptContentHeightKey.self,
                                                   value: geo.size.height)
                        })
                        .contextMenu {
                            Button(role: .destructive) {
                                viewModel.clearTranscript()
                                VoiceLog.log("cleared transcript via long-press")
                            } label: {
                                PsycheLabel(AppLocalized("Clear", comment: "Clear transcript context menu"), icon: .trash)
                            }
                        }
                        .overlay(TranscriptScrollProbe(state: transcriptScroll).frame(width: 0, height: 0))
                        .id("voiceTranscriptTail")
                }
                .onPreferenceChange(TranscriptContentHeightKey.self) { h in
                    if abs(h - transcriptContentHeight) > 1 {
                        VoiceLog.log("[panel-lifecycle] transcriptContentHeight \(Int(transcriptContentHeight))→\(Int(h)) effectiveH=\(Int(effectiveHeight))")
                        if transcriptContentHeight - h > 120 {
                            VoiceLog.log("[panel-collapse] LARGE transcript shrink \(Int(transcriptContentHeight))→\(Int(h)) (Δ\(Int(transcriptContentHeight - h))) effectiveH=\(Int(effectiveHeight)) — watch the next [InputBarHealth] line for a stalled composer")
                        }
                    }
                    transcriptContentHeight = h
                }
                .onChange(of: viewModel.transcript) { _ in
                    withAnimation(PsycheMotion.resolved(.linear(duration: 0.12), reduceMotion: reduceMotion)) {
                        proxy.scrollTo("voiceTranscriptTail", anchor: .bottom)
                    }
                }
            }
            .onTapGesture(count: 2) { viewModel.beginEditing() }
        }
        }
        .padding(.horizontal, 32)
    }

    // MARK: - Controls

    /// Active ASR engine + its group, tappable to open the model selector.
    private var modelChip: some View {
        Button {
            showModelSelector = true
        } label: {
            HStack(spacing: 5) {
                if let g = activeGroupName {
                    Text(g)
                        .font(PsycheTypography.labelSmall)
                        .foregroundStyle(PsycheColors.textSecondary)
                        .lineLimit(1)
                    Text("·").font(PsycheTypography.labelSmall).foregroundStyle(PsycheColors.textTertiary)
                }
                Text(activeModelLabel)
                    .font(PsycheTypography.labelMedium)
                    .foregroundStyle(PsycheColors.textPrimary)
                    .lineLimit(1)
                PsycheIconView(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(PsycheColors.iconDisclosure)
            }
            .padding(.horizontal, PsycheSpacing.smPlus)
            .padding(.vertical, PsycheSpacing.xs)
            .background(Capsule().fill(PsycheColors.bgTertiary))
            .overlay {
                Capsule().strokeBorder(PsycheColors.borderLight, lineWidth: PsycheSpacing.px)
                    .allowsHitTesting(false)
            }
            .contentShape(Capsule())
        }
        .buttonStyle(PsychePressableButtonStyle())
    }

    /// Recognition-language switcher (options from the system's preferred locales).
    private var languageMenu: some View {
        Menu {
            ForEach(VoiceLanguages.options) { opt in
                Button {
                    viewModel.language = opt.code
                } label: {
                    if viewModel.language == opt.code {
                        PsycheLabel(opt.label, icon: .check)
                    } else {
                        Text(opt.label)
                    }
                }
            }
        } label: {
            PsycheIconView(systemName: "globe")
                .font(.system(size: 16, weight: .medium))
                .modifier(ComposerSecondaryControlSurface())
        }
        .accessibilityLabel(Text("Recognition language: \(VoiceLanguages.option(for: viewModel.language).label)", comment: "Inline voice language switch"))
    }

    // MARK: - Voice correction — design §15.3

    /// Top-right slot: globe (switch recognition language) ⇄ manual AI-correction button.
    @ViewBuilder
    private var voiceCorrectionOrLanguageMenu: some View {
        if viewModel.isEditingTranscript {
            Color.clear.frame(width: PsycheMetrics.Composer.buttonVisualSize, height: PsycheMetrics.Composer.buttonVisualSize)
        } else if !viewModel.transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            correctionButton
                .transition(reduceMotion ? .identity : .scale.combined(with: .opacity))
        } else {
            languageMenu
                .transition(reduceMotion ? .identity : .scale.combined(with: .opacity))
        }
    }

    /// Standing "AI correction" button.
    private var correctionButton: some View {
        Button {
            if !VoiceCorrectionCollectionConsent.shared.hasPrompted {
                showCollectionConsentPrompt = true
            } else {
                runManualCorrection()
            }
        } label: {
            ZStack {
                if isCorrecting {
                    ProgressView().controlSize(.small)
                } else {
                    PsycheIconView(systemName: "sparkles")
                        .font(.system(size: 16, weight: .medium))
                }
            }
            .modifier(ComposerSecondaryControlSurface(isActive: true))
        }
        .buttonStyle(PsychePressableButtonStyle())
        .disabled(isCorrecting)
        .accessibilityLabel(Text("Correct transcript with AI", comment: "Voice manual-correction button"))
        .alert(AppLocalized("Improve voice corrections?",
                      comment: "One-time prompt: enable correction data collection"),
               isPresented: $showCollectionConsentPrompt) {
            Button(AppLocalized("Enable", comment: "Enable correction data collection")) {
                VoiceCorrectionCollectionConsent.shared.isEnabled = true
                VoiceCorrectionCollectionConsent.shared.hasPrompted = true
                runManualCorrection()
            }
            Button(AppLocalized("Not Now", comment: "Decline correction data collection"),
                   role: .cancel) {
                VoiceCorrectionCollectionConsent.shared.hasPrompted = true
                runManualCorrection()
            }
        } message: {
            Text("Psyche can store your transcript fixes (original → corrected pairs) and accepted AI corrections in a local on-device database to make future voice corrections smarter. Nothing is uploaded. You can change this or clear the data anytime in Settings → Permissions.",
                 comment: "One-time prompt body: correction data collection")
        }
    }

    /// User tapped the AI-correction button.
    private func runManualCorrection() {
        let text = viewModel.transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !viewModel.isEditingTranscript, !isCorrecting else { return }
        isCorrecting = true
        VoiceLog.log("[VoiceCorrection] manual correction requested transcript=\"\(text.prefix(40))\" len=\(text.count)")

        let context = conversationContext?() ?? .empty
        Task {
            let suggestion = await VoiceCorrectionEngine.shared.correct(
                transcript: text,
                locale: PhoneticNormalizerRegistry.normalizedLocaleKey(viewModel.language),
                context: context,
                trigger: "manual")
            await MainActor.run {
                isCorrecting = false
                guard viewModel.transcript.trimmingCharacters(in: .whitespacesAndNewlines) == text else {
                    VoiceLog.log("[VoiceCorrection] manual result discarded — transcript changed during run")
                    return
                }
                if suggestion.hasChange {
                    VoiceLog.log("[VoiceCorrection] manual applied: \(suggestion.diffSummary)")
                    withAnimation(.easeInOut(duration: 0.2)) {
                        viewModel.setTranscript(suggestion.corrected)
                    }
                    inputText = suggestion.corrected
                    Task.detached(priority: .utility) {
                        await VoiceCorrectionRecorder.shared.recordSuggestionAccepted(
                            original: suggestion.original,
                            corrected: suggestion.corrected,
                            summary: suggestion.diffSummary)
                    }
                } else {
                    let reason = suggestion.rejectedReason ?? "none"
                    VoiceLog.log("[VoiceCorrection] manual: no change (reason=\(reason))")
                    if reason == "llm_timeout" || reason.hasPrefix("llm_error") {
                        PsycheToast.show(AppLocalized("Correction failed, original kept",
                                               comment: "Voice: AI correction call failed (timeout/error); transcript left unchanged"),
                                        systemImage: "exclamationmark.triangle.fill")
                    } else {
                        PsycheToast.show(AppLocalized("No corrections needed",
                                               comment: "Voice: AI found nothing to fix"),
                                        systemImage: "sparkles")
                    }
                }
            }
        }
    }

    /// True when the spinner is showing but mic is idle - tapping should cancel.
    private var showCancelIcon: Bool {
        viewModel.isTranscribing && viewModel.state != .recording
    }

    /// The mic button plus, once a transcription has stalled, the "Switch Model" pill just to its right.
    private var micButtonWithSwitch: some View {
        micButton
            .overlay(alignment: .leading) {
                if viewModel.isASRStalled {
                    switchModelButton
                        .fixedSize()
                        .offset(x: micDiameter + 10)
                        .transition(.opacity)
                }
            }
            .animation(.easeInOut(duration: 0.2), value: viewModel.isASRStalled)
    }

    /// Offered once a transcription has had no result for `VoiceInputViewModel.asrStallThreshold` and a
    /// next voice model exists.
    private var switchModelButton: some View {
        Button {
            viewModel.skipStalledTranscription()
        } label: {
            HStack(spacing: 4) {
                PsycheIconView(systemName: "forward.end.fill", size: 10, fallbackWeight: .semibold)
                Text("Switch Model", comment: "Voice ASR stalled: short label of the button that retries on the next voice model")
                    .font(PsycheTypography.labelMedium)
                    .lineLimit(1)
            }
            .foregroundStyle(PsycheColors.textSecondary)
            .padding(.horizontal, PsycheSpacing.smPlus)
            .padding(.vertical, PsycheSpacing.xsPlus)
            .background(Capsule().fill(PsycheColors.bgListIcon))
            .overlay(Capsule().strokeBorder(PsycheColors.borderListIcon, lineWidth: PsycheSpacing.px))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("Retry with the next voice model", comment: "Voice ASR: skip a stalled model button"))
    }

    private var micButton: some View {
        Button {
            if showCancelIcon {
                viewModel.cancelTranscription()
            } else {
                viewModel.handleMainButtonTap()
            }
        } label: {
            ZStack {
                if viewModel.isTranscribing {
                    TimelineView(.animation(paused: reduceMotion)) { context in
                        let t = reduceMotion ? 0 : context.date.timeIntervalSinceReferenceDate
                        let angle = Angle(degrees: (t / 0.9).truncatingRemainder(dividingBy: 1) * 360)
                        TranscribingRingArc(color: .accentColor, disc: micDiameter)
                            .rotationEffect(angle)
                    }
                }

                switch viewModel.state {
                case .recording:
                    VoiceWaveformView(
                        levels: Array(viewModel.waveformLevels.suffix(7)),
                        tint: viewModel.isTranscribing ? .black : PsycheColors.interactivePrimaryLabel,
                        height: expanded ? PsycheSpacing.xxl : 18
                    )
                default:
                    if showCancelIcon {
                        PsycheIconView(systemName: "xmark")
                            .font(.system(size: expanded ? 22 : 16, weight: .semibold))
                            .foregroundStyle(viewModel.isTranscribing ? .black : PsycheColors.iconPrimary)
                    } else {
                        PsycheIconView(systemName: "mic.fill")
                            .font(.system(size: expanded ? 24 : 18, weight: .medium))
                            .foregroundStyle(viewModel.isTranscribing ? .black : PsycheColors.iconPrimary)
                    }
                }
            }
            .frame(width: micDiameter, height: micDiameter)
            .background { micDisc }
            .contentShape(Circle())
            .animation(voiceAppearanceAnimation, value: viewModel.state)
            .animation(voiceAppearanceAnimation, value: viewModel.isTranscribing)
        }
        .buttonStyle(PsychePressableButtonStyle())
        .disabled(viewModel.permissionDenied)
        .accessibilityLabel(showCancelIcon
            ? Text("Cancel transcription", comment: "Voice cancel transcription")
            : Text("Toggle recording", comment: "Inline voice mic"))
    }

    private var micDisc: some View {
        Group {
            if viewModel.isTranscribing {
                Circle()
                    .fill(Color.white)
                    .frame(width: micDiameter, height: micDiameter)
            } else {
                Circle()
                    .fill(viewModel.state == .recording ? PsycheColors.interactivePrimaryBg : PsycheColors.bgListIcon)
                    .frame(width: micDiameter, height: micDiameter)
                    .overlay {
                        Circle().strokeBorder(PsycheColors.borderListIcon, lineWidth: PsycheSpacing.px)
                            .allowsHitTesting(false)
                    }
            }
        }
        .shadow(color: .black.opacity(0.14), radius: expanded ? 7 : 5, y: 2)
    }

    // MARK: - [T-ios-context-usage-hint] Usage line in the status row

    /// The status text: the usage line while one is showing, else `stateLabel`.
    @ViewBuilder
    private var statusLineText: some View {
        if let hint = voiceUsageHint {
            Text(Self.highlightedUsageLine(hint))
                .transition(.opacity)
                .id("usage-\(hint.generation)")
        } else if showsRecognitionStatus && !reduceTransparency {
            PsycheShimmeringText(Text(stateLabel))
                .transition(.opacity)
        } else {
            Text(stateLabel)
                .transition(.opacity)
        }
    }

    /// Fixed display window for the usage line on the voice panel.
    static let usageHintDuration: TimeInterval = 3.5
    /// Same debounce as the composer: a burst of quick turns shows one line.
    static let usageHintDebounce: TimeInterval = 0.4

    /// Applies the panel-side tint to the number segments.
    static func highlightedUsageLine(_ hint: ContextUsageHint) -> AttributedString {
        var attributed = AttributedString(hint.text)
        if let tone = usageTint(for: hint.tier) {
            for segment in hint.highlights {
                guard let range = attributed.range(of: segment) else { continue }
                attributed[range].foregroundColor = tone
                attributed[range].font = .subheadline.weight(.medium)
            }
        }
        if let segment = hint.quotaHighlight, let tone = usageTint(for: hint.quotaTier),
           let range = attributed.range(of: segment, options: .backwards) {
            attributed[range].foregroundColor = tone
            attributed[range].font = .subheadline.weight(.medium)
        }
        return attributed
    }

    /// Tints for the dark voice surface.
    static func usageTint(for tier: ContextUsage.Tier) -> Color? {
        switch tier {
        case .normal: return nil
        case .warning: return Color(UIColor.systemOrange).opacity(0.70)
        case .critical: return Color(UIColor.systemRed).opacity(0.78)
        }
    }

    private var stateLabel: String {
        if viewModel.permissionDenied {
            return AppLocalized("Microphone access denied — enable it in Settings", comment: "Inline voice permission denied")
        }
        if let err = viewModel.startError {
            return AppLocalized("Couldn't start microphone: \(err)", comment: "Inline voice start error")
        }
        if viewModel.isEditingTranscript {
            return AppLocalized("Editing — tap mic to resume", comment: "Inline voice editing state")
        }
        if viewModel.isFinishingForSend {
            return AppLocalized("Transcribing, then sending…", comment: "Voice input: status while a tapped Send waits for speech recognition to finish")
        }
        if showCancelIcon {
            return AppLocalized("Recognizing…", comment: "Inline voice processing")
        }
        switch viewModel.state {
        case .waiting:
            if !viewModel.transcript.isEmpty {
                let tips = [
                    AppLocalized("Double-tap text to edit", comment: "Voice tip: edit transcript"),
                    AppLocalized("Tap mic to continue", comment: "Voice tip: resume dictation"),
                    AppLocalized("Hold ⌫ to clear all", comment: "Voice tip: long press delete to clear"),
                ]
                return tips[viewModel.resultTipIndex % tips.count]
            }
            return AppLocalized("Tap to speak", comment: "Inline voice waiting")
        case .recording:
            let tips = [
                AppLocalized("Tap to transcribe", comment: "Voice tip: tap mic to stop and transcribe"),
                AppLocalized("Listening…", comment: "Voice tip: steady recording"),
                AppLocalized("Long press to paste", comment: "Voice tip: paste from clipboard"),
                AppLocalized("Listening…", comment: "Voice tip: steady recording"),
            ]
            return tips[viewModel.recordingTipIndex % tips.count]
        case .processing: return AppLocalized("Recognizing…", comment: "Inline voice processing")
        case .result:
            let tips = [
                AppLocalized("Double-tap text to edit", comment: "Voice tip: edit transcript"),
                AppLocalized("Tap mic to continue", comment: "Voice tip: resume dictation"),
                AppLocalized("Hold ⌫ to clear all", comment: "Voice tip: long press delete to clear"),
            ]
            return tips[viewModel.resultTipIndex % tips.count]
        }
    }
}
