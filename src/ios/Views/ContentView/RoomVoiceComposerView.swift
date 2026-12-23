//
//  RoomVoiceComposerView.swift
//  Psyche - Compact inline voice panel for the group-room composer
//
//  Shown inside the room composer capsule while `voiceInputActive` is true.
//  Reuses `VoiceInputViewModel` (the same dictation engine as the main chat's
//  InlineVoiceInputView) and keeps both directions of the transcript ↔
//  `draftText` sync so typed text is preserved, dictation lands in the
//  composer, and the room's Send button can send (deferring until recognition
//  finishes via `finishCaptureForSend`).
//

import SwiftUI
import UIKit

struct RoomVoiceComposerView: View {
    @ObservedObject var viewModel: VoiceInputViewModel
    @Binding var inputText: String

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let listenDiameter: CGFloat = 44

    private var isRecording: Bool { viewModel.state == .recording }

    /// While transcribing without actively recording, the mic button becomes
    /// a cancel control (same rule as `InlineVoiceInputView`).
    private var showCancelIcon: Bool {
        viewModel.isTranscribing && viewModel.state != .recording
    }

    private var statusText: String {
        if viewModel.permissionDenied {
            return AppLocalized("Microphone access denied — enable it in Settings")
        }
        if let error = viewModel.startError {
            return AppLocalized("Couldn't start microphone: \(error)")
        }
        if viewModel.isFinishingForSend {
            return AppLocalized("Transcribing, then sending…")
        }
        if showCancelIcon {
            return AppLocalized("Recognizing…")
        }
        switch viewModel.state {
        case .waiting:
            return viewModel.transcript.isEmpty
                ? AppLocalized("Tap to speak")
                : AppLocalized("Tap mic to continue")
        case .recording:
            return AppLocalized("Listening…")
        case .processing:
            return AppLocalized("Recognizing…")
        case .result:
            return AppLocalized("Tap mic to continue")
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: PsycheSpacing.sm) {
            if !viewModel.transcript.isEmpty {
                Text(verbatim: viewModel.transcript)
                    .font(PsycheTypography.bodyLarge)
                    .foregroundStyle(PsycheColors.textPrimary)
                    .lineLimit(1...3)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            HStack(alignment: .center, spacing: PsycheSpacing.smPlus) {
                listenButton
                VStack(alignment: .leading, spacing: PsycheSpacing.xs) {
                    Text(verbatim: statusText)
                        .font(PsycheTypography.bodySmall)
                        .foregroundStyle(PsycheColors.textSecondary)
                        .lineLimit(2)
                    if viewModel.permissionDenied {
                        Button {
                            openSettings()
                        } label: {
                            Text("Open Settings")
                                .font(PsycheTypography.labelMedium)
                                .foregroundStyle(PsycheColors.textAccent)
                        }
                        .buttonStyle(.plain)
                    } else if isRecording {
                        VoiceWaveformView(
                            state: viewModel.waveformState,
                            visibleBarCount: 10,
                            tint: PsycheColors.textAccent,
                            height: PsycheSpacing.xl
                        )
                    }
                }
                Spacer(minLength: 0)
            }

            if let error = viewModel.transcribeError, !error.isEmpty, !viewModel.isFinishingForSend {
                HStack(alignment: .top, spacing: PsycheSpacing.xs) {
                    PsycheIconView(systemName: "exclamationmark.triangle.fill", size: 10)
                        .foregroundStyle(PsycheColors.statusWarningText)
                    Text(verbatim: error)
                        .font(PsycheTypography.labelSmall)
                        .foregroundStyle(PsycheColors.textSecondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(.horizontal, PsycheComposerGeometry.horizontalPadding)
        .padding(.top, PsycheSpacing.md)
        .padding(.bottom, PsycheSpacing.xs)
        .frame(maxWidth: .infinity, alignment: .leading)
        .onAppear {
            viewModel.setTranscript(inputText)
            viewModel.prepare()
        }
        .onDisappear {
            viewModel.stopListening()
        }
        .onChange(of: viewModel.transcript) { newValue in
            // Mirror recognized text into the composer draft. Never auto-send;
            // the user reviews the transcript and taps Send.
            if inputText != newValue {
                inputText = newValue
            }
        }
        .onChange(of: inputText) { newValue in
            // Keep external edits (e.g. clearing after send) in sync without
            // clobbering a recognition result that is already equal.
            if viewModel.transcript != newValue {
                viewModel.setTranscript(newValue)
            }
        }
    }

    /// Compact tap-to-talk / stop / cancel button. Mirrors the main voice
    /// panel's mic disc states (idle disc, recording waveform, transcribing
    /// ring) at room-composer scale.
    private var listenButton: some View {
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
                        let time = reduceMotion ? 0 : context.date.timeIntervalSinceReferenceDate
                        let angle = Angle(degrees: (time / 0.9).truncatingRemainder(dividingBy: 1) * 360)
                        TranscribingRingArc(color: .accentColor, disc: listenDiameter)
                            .rotationEffect(angle)
                    }
                }

                if isRecording {
                    VoiceWaveformView(
                        state: viewModel.waveformState,
                        visibleBarCount: 7,
                        tint: viewModel.isTranscribing ? .black : PsycheColors.interactivePrimaryLabel,
                        height: 18
                    )
                } else if showCancelIcon {
                    PsycheIconView(systemName: "xmark", size: 15, fallbackWeight: .semibold)
                        .foregroundStyle(viewModel.isTranscribing ? .black : PsycheColors.iconPrimary)
                } else {
                    PsycheIconView(systemName: "mic.fill", size: 16, fallbackWeight: .medium)
                        .foregroundStyle(viewModel.isTranscribing ? .black : PsycheColors.iconPrimary)
                }
            }
            .frame(width: listenDiameter, height: listenDiameter)
            .background { listenDisc }
            .contentShape(Circle())
            .animation(PsycheMotion.resolved(PsycheMotion.quick, reduceMotion: reduceMotion), value: viewModel.state)
            .animation(PsycheMotion.resolved(PsycheMotion.quick, reduceMotion: reduceMotion), value: viewModel.isTranscribing)
        }
        .buttonStyle(PsychePressableButtonStyle())
        .disabled(viewModel.permissionDenied)
        .accessibilityLabel(showCancelIcon ? Text("Cancel transcription") : Text("Toggle recording"))
    }

    private var listenDisc: some View {
        Group {
            if viewModel.isTranscribing {
                Circle().fill(Color.white)
            } else {
                Circle()
                    .fill(isRecording ? PsycheColors.interactivePrimaryBg : PsycheColors.bgListIcon)
                    .overlay {
                        Circle()
                            .strokeBorder(PsycheColors.borderListIcon, lineWidth: PsycheSpacing.px)
                            .allowsHitTesting(false)
                    }
            }
        }
        .shadow(color: .black.opacity(0.14), radius: 5, y: 2)
    }

    private func openSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }
}
