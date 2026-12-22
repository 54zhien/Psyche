//
//  ChatSendButton.swift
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

private let psycheLogger = AppLogger(category: "PsycheURL")

// MARK: - Composer send / stop button  [T-sub-agents-busy]

/// The composer's trailing button, in its own struct so it can observe `AgentJobRegistry` directly.
struct ChatSendButton: View {
    nonisolated static let visualSize: CGFloat = PsycheMetrics.Composer.buttonVisualSize

    @ObservedObject var vm: AIChatViewModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let canSend: Bool
    let canEnqueue: Bool
    /// Send was tapped while voice input still owed text: the mic is stopping and recognition is finishing,
    /// then the message goes out by itself.
    var isWaitingToSendVoice: Bool = false
    let onSend: () -> Void
    let onEnqueue: () -> Void
    /// Reports the full busy state (own loop, sub agents, scheduled follow-up) upward so the composer can
    /// decide when the send ellipse must stay visible even though the input is empty (Stop takes its place
    /// there).
    var onBusyChange: ((Bool) -> Void)? = nil

    @ObservedObject private var jobs = AgentJobRegistry.shared
    /// The tracker's ACTIVE conversations - the same set background keep-alive and the list spinner read.
    @ObservedObject private var tracker = SessionActivityTracker.shared

    /// Confirmation before Stop takes this conversation's timers down with the reply.
    @State private var showScheduledStopConfirm = false

    /// Settings > Appearance > Confirm Before Stopping.
    @AppStorage(StopConfirmPolicy.settingsKey) private var confirmBeforeStopping: Bool = StopConfirmPolicy.defaultValue
    @State private var showStopConfirm = false
    /// Whether the reply loop itself was running when the dialog opened.
    @State private var stopConfirmOpenedWhileProcessing = false
    /// Times the reply loop has stopped running since this button appeared, and that count when the dialog
    /// opened: a different count means the turn the dialog was about has ended, even if a queued one now
    /// runs.
    @State private var processingEndCount = 0
    @State private var stopConfirmEndCount = 0

    /// Same key as Settings > Appearance > Return Key (0 = newline, 1 = send) and the composer's Return
    /// handling, so the long-press menu and Settings are one setting.
    @AppStorage("returnKeyBehavior") private var returnKeyBehavior: Int = 0

    /// Holds the CURRENT tap action.
    @State private var primaryActionBox = SendPrimaryActionBox()
    /// The stop button's own box, for the same reason: its tap reads `hasLiveScheduled` and
    /// `confirmBeforeStopping`, which a closure kept from the first render would see frozen.
    @State private var stopActionBox = SendPrimaryActionBox()

    /// True when this conversation owns a timer that will still fire.
    private var hasLiveScheduled: Bool {
        guard let sid = vm.sessionId else { return false }
        return jobs.hasLiveScheduledJobs(createdBy: sid)
    }

    /// True while a delegated sub agent of this conversation is still running.
    private var hasRunningSubAgent: Bool {
        guard let sid = vm.sessionId else { return false }
        return jobs.hasActiveChildren(parent: sid)
    }

    /// Busy = own loop running, a sub agent still working for us, or - since - a scheduled follow-up of
    /// ours still due.
    private var isBusy: Bool {
        vm.isProcessing || hasRunningSubAgent || (vm.sessionId.map(tracker.isBusy) ?? false)
    }

    var body: some View {
        Group {
            if isWaitingToSendVoice {
                ProgressView()
                    .controlSize(.small)
                    .tint(PsycheColors.interactivePrimaryLabel)
                    .frame(width: PsycheComposerGeometry.sendSize.width,
                           height: PsycheComposerGeometry.sendSize.height)
                    .background(PsycheColors.interactivePrimaryBg, in: Capsule())
                    .contentShape(ComposerControlHitShape())
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text("Transcribing, then sending…", comment: "Voice input: status while a tapped Send waits for speech recognition to finish"))
            } else if vm.isProcessing && canEnqueue {
                returnModeMenu(primaryAction: onEnqueue) {
                    actionGlyph(.arrowUp)
                }
                .accessibilityLabel(Text("Add to queue", comment: "VoiceOver label for the send button while a reply is generating"))
                .accessibilityHint(Text("Queues this message to send after the current reply finishes", comment: "VoiceOver hint for the queue button"))
            } else if isBusy && !canSend {
                stopModeMenu(primaryAction: {
                    switch StopConfirmPolicy.onTap(hasLiveScheduled: hasLiveScheduled,
                                                   confirmEnabled: confirmBeforeStopping) {
                    case .confirmScheduled:
                        showScheduledStopConfirm = true
                    case .confirmStop:
                        stopConfirmOpenedWhileProcessing = vm.isProcessing
                        stopConfirmEndCount = processingEndCount
                        showStopConfirm = true
                    case .stopNow:
                        vm.stopByUser()
                    }
                }) {
                    actionGlyph(.stop)
                }
                .alert(AppLocalized("Scheduled Tasks Planned"), isPresented: $showScheduledStopConfirm) {
                    Button(AppLocalized("Stop All"), role: .destructive) { vm.stopByUser() }
                    Button(AppLocalized("Cancel"), role: .cancel) {}
                } message: {
                    Text(AppLocalized("This conversation has scheduled tasks planned. Stopping will also cancel them."))
                }
                .alert(AppLocalized("Stop this task?"), isPresented: $showStopConfirm) {
                    Button(AppLocalized("Stop"), role: .destructive) {
                        guard StopConfirmPolicy.confirmStillApplies(openedWhileProcessing: stopConfirmOpenedWhileProcessing,
                                                                    endCountAtOpen: stopConfirmEndCount,
                                                                    endCountNow: processingEndCount,
                                                                    isBusy: isBusy) else {
                            psycheLogger.info("[StopConfirm] Stop tapped after the task ended; ignored")
                            return
                        }
                        vm.stopByUser()
                    }
                    Button(AppLocalized("Keep Running"), role: .cancel) {}
                } message: {
                    Text(AppLocalized("The current reply and any running tools will be stopped."))
                }
                .accessibilityLabel(vm.isProcessing
                    ? Text("Stop generating", comment: "VoiceOver label for the stop button")
                    : hasRunningSubAgent
                        ? Text("Stop sub agents", comment: "VoiceOver label for the stop button while only background sub agents are running")
                        : Text("Stop scheduled tasks", comment: "VoiceOver label for the stop button while the conversation only waits on its scheduled tasks"))
                .accessibilityHint(Text("Stops the reply that is being generated", comment: "VoiceOver hint for the stop button"))
            } else {
                returnModeMenu(primaryAction: { if canSend { onSend() } }) {
                    actionGlyph(.arrowUp, enabled: canSend)
                }
                .accessibilityLabel(Text("Send", comment: "VoiceOver label for the send button"))
            }
        }
        .buttonStyle(ComposerSendPressStyle())
        .animation(PsycheMotion.resolved(PsycheMotion.quick, reduceMotion: reduceMotion), value: canSend)
        .animation(PsycheMotion.resolved(PsycheMotion.quick, reduceMotion: reduceMotion), value: canEnqueue)
        .animation(PsycheMotion.resolved(PsycheMotion.quick, reduceMotion: reduceMotion), value: isBusy)
        .animation(PsycheMotion.resolved(PsycheMotion.quick, reduceMotion: reduceMotion), value: isWaitingToSendVoice)
        .onReceive(vm.$isProcessing) { processing in
            guard !processing else { return }
            processingEndCount &+= 1
            if showStopConfirm && stopConfirmOpenedWhileProcessing {
                showStopConfirm = false
            }
        }
        .onChange(of: isBusy) { busy in
            if !busy {
                showStopConfirm = false
                showScheduledStopConfirm = false
            }
            onBusyChange?(busy)
        }
        .onAppear { _ = onBusyChange?(isBusy) }
    }

    /// The send control: tap = `primaryAction`, long-press = a single-choice menu for what the Return key
    /// does, to switch it on the spot instead of via Settings > Appearance.
    private func actionGlyph(_ icon: PsycheIcon, enabled: Bool = true) -> some View {
        ComposerSendIcon(icon: icon, enabled: enabled)
    }

    private struct ComposerSendPressStyle: ButtonStyle {
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        func makeBody(configuration: Configuration) -> some View {
            configuration.label
                .opacity(configuration.isPressed ? PsycheMotion.pressedOpacity : 1)
                .animation(PsycheMotion.resolved(PsycheMotion.quick, reduceMotion: reduceMotion), value: configuration.isPressed)
        }
    }

    @ViewBuilder
    private func returnModeMenu<Label: View>(primaryAction: @escaping () -> Void,
                                             @ViewBuilder label: () -> Label) -> some View {
        if #available(iOS 26, *) {
            glassReturnModeMenu(primaryAction: primaryAction, label: label)
        } else {
            Button(action: primaryAction) { label() }
                .keyboardShortcut(.return, modifiers: .command)
                .contextMenu { returnModePicker }
                .accessibilityAction(named: Text("Return key options", comment: "VoiceOver action on the send button that opens the Return-key mode menu")) {
                    setReturnMode(returnKeyBehavior == 1 ? 0 : 1)
                }
        }
    }

    private var returnModePicker: some View {
        Picker(selection: returnModeBinding) {
            PsycheLabel(AppLocalized("Return sends"), systemName: "paperplane").tag(1)
            PsycheLabel(AppLocalized("Return adds a new line"), systemName: "return").tag(0)
        } label: {
            Text("Return Key")
        }
        .pickerStyle(.inline)
    }

    /// iOS 26+: `Menu(primaryAction:)`, rendered as Liquid Glass that morphs out of the button itself.
    @available(iOS 26, *)
    private func glassReturnModeMenu<Label: View>(primaryAction: @escaping () -> Void,
                                                  @ViewBuilder label: () -> Label) -> some View {
        primaryActionBox.action = primaryAction
        return Menu {
            returnModePicker
        } label: {
            label()
        } primaryAction: { [primaryActionBox] in
            primaryActionBox.action()
        }
        .menuIndicator(.hidden)
        .background(
            Button("", action: primaryAction)
                .keyboardShortcut(.return, modifiers: .command)
                .opacity(0)
                .accessibilityHidden(true)
        )
        .accessibilityAction(named: Text("Return key options", comment: "VoiceOver action on the send button that opens the Return-key mode menu")) {
            setReturnMode(returnKeyBehavior == 1 ? 0 : 1)
        }
    }

    /// The stop control: tap = `primaryAction`, long-press = a single-choice menu for Confirm Before
    /// Stopping, the same gesture split (and the same iOS 26 / iOS 16-25 split) as the send button's
    /// Return-key menu above.
    @ViewBuilder
    private func stopModeMenu<Label: View>(primaryAction: @escaping () -> Void,
                                           @ViewBuilder label: () -> Label) -> some View {
        if #available(iOS 26, *) {
            glassStopModeMenu(primaryAction: primaryAction, label: label)
        } else {
            Button(action: primaryAction) { label() }
                .contextMenu { stopModePicker }
                .accessibilityAction(named: Text("Stop button options", comment: "VoiceOver action on the stop button that switches between stopping at once and confirming first")) {
                    setStopMode(confirm: !confirmBeforeStopping)
                }
        }
    }

    @available(iOS 26, *)
    private func glassStopModeMenu<Label: View>(primaryAction: @escaping () -> Void,
                                                @ViewBuilder label: () -> Label) -> some View {
        stopActionBox.action = primaryAction
        return Menu {
            stopModePicker
        } label: {
            label()
        } primaryAction: { [stopActionBox] in
            stopActionBox.action()
        }
        .menuIndicator(.hidden)
        .accessibilityAction(named: Text("Stop button options", comment: "VoiceOver action on the stop button that switches between stopping at once and confirming first")) {
            setStopMode(confirm: !confirmBeforeStopping)
        }
    }

    private var stopModePicker: some View {
        Picker(selection: Binding(get: { confirmBeforeStopping }, set: { setStopMode(confirm: $0) })) {
            PsycheLabel(AppLocalized("Stop Immediately"), icon: .stopCircle).tag(false)
            PsycheLabel(AppLocalized("Confirm Before Stopping"), icon: .questionCircle).tag(true)
        } label: {
            Text(AppLocalized("Stop Button"))
        }
        .pickerStyle(.inline)
    }

    private func setStopMode(confirm: Bool) {
        guard confirm != confirmBeforeStopping else { return }
        confirmBeforeStopping = confirm
        UISelectionFeedbackGenerator().selectionChanged()
        psycheLogger.info("[StopConfirm] set from stop-button menu: \(confirm ? "confirm" : "immediate")")
    }

    private var returnModeBinding: Binding<Int> {
        Binding(get: { returnKeyBehavior }, set: { setReturnMode($0) })
    }

    private func setReturnMode(_ mode: Int) {
        guard mode != returnKeyBehavior else { return }
        returnKeyBehavior = mode
        UISelectionFeedbackGenerator().selectionChanged()
        psycheLogger.info("[ReturnMode] set from send-button menu: \(mode == 1 ? "send" : "newline")")
    }
}

// BEGIN StopConfirmPolicy
/// What a tap on the composer's stop button does.
enum StopConfirmPolicy {
    /// UserDefaults key of Settings > Appearance > Confirm Before Stopping.
    static let settingsKey = "chat.confirmBeforeStopping"
    /// OFF: the stop button stops at once unless the user opts in (Settings, the stop button's long-press,
    /// or psyche-config).
    static let defaultValue = false

    enum TapAction: Equatable {
        /// Stopping would also cancel planned scheduled tasks: that warning.
        case confirmScheduled
        /// Ask "Stop this task?".
        case confirmStop
        /// Stop at once (the setting is off).
        case stopNow
    }

    /// Only reached while the stop button is shown, i.e. the conversation is busy.
    static func onTap(hasLiveScheduled: Bool, confirmEnabled: Bool) -> TapAction {
        if hasLiveScheduled { return .confirmScheduled }
        return confirmEnabled ? .confirmStop : .stopNow
    }

    /// Whether the dialog's Stop still refers to the task it was opened for.
    static func confirmStillApplies(openedWhileProcessing: Bool, endCountAtOpen: Int,
                                    endCountNow: Int, isBusy: Bool) -> Bool {
        guard isBusy else { return false }
        return !openedWhileProcessing || endCountAtOpen == endCountNow
    }
}
// END StopConfirmPolicy

// MARK: - Shared send glyph

/// Theme-colored horizontal ellipse for the send control, shared by the main chat composer and group
/// chat rooms so send / queue / stop / round-stop all keep the same capsule shape instead of morphing
/// circle ↔ ellipse.
struct ComposerSendIcon: View {
    let icon: PsycheIcon
    var enabled: Bool = true

    var body: some View {
        PsycheIconView(icon, size: 22)
            .foregroundStyle(PsycheColors.interactivePrimaryLabel)
            .frame(width: PsycheComposerGeometry.sendSize.width,
                   height: PsycheComposerGeometry.sendSize.height)
            .background(PsycheColors.interactivePrimaryBg, in: Capsule())
            .opacity(enabled ? 1 : PsycheMotion.disabledOpacity)
            .contentShape(ComposerControlHitShape())
    }
}
