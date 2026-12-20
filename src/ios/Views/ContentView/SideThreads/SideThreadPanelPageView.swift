//
//  SideThreadPanelPageView.swift
//  Psyche - side-thread floating panel
//
//  One page of the side-thread carousel: a continuous 36 pt glass card with
//  the panel's own top chrome (close, title, options) above a fully reused
//  AIChatView for the side thread. The chat keeps its opaque canvas off via
//  the `chatPanelEmbedded` environment flag so the glass carries through.
//

import SwiftUI

struct SideThreadPanelPageView: View, Equatable {
    let thread: ChatSession
    let panelWidth: CGFloat
    let panelHeight: CGFloat
    let keyboardVisible: Bool
    let phoneCompact: Bool
    let isArchiving: Bool
    let onClose: () -> Void
    let onRename: (ChatSession) -> Void
    let onArchive: (ChatSession) -> Void
    let onPageAppear: () -> Void

    @State private var hasOnScreenClaim = false

    static func == (lhs: SideThreadPanelPageView, rhs: SideThreadPanelPageView) -> Bool {
        lhs.thread == rhs.thread
            && lhs.panelWidth == rhs.panelWidth
            && lhs.panelHeight == rhs.panelHeight
            && lhs.keyboardVisible == rhs.keyboardVisible
            && lhs.phoneCompact == rhs.phoneCompact
            && lhs.isArchiving == rhs.isArchiving
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            EmbeddedSideThreadChat(
                sessionId: thread.id,
                bottomPadding: composerBottomPadding
            )
            .equatable()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: panelWidth, height: panelHeight)
        .psycheFloatingGlassSheet(
            cornerRadius: SideThreadPanelLayout.cornerRadius,
            tint: nil,
            interactive: false,
            showsShadow: true
        )
        .onAppear {
            if !hasOnScreenClaim {
                ViewModelCache.shared.setOnScreen(thread.id, true)
                hasOnScreenClaim = true
            }
            // Host schedules a reconcile for a later runloop turn, after the
            // embedded AIChatView's own onAppear has restored its ownership.
            onPageAppear()
        }
        .onDisappear {
            if hasOnScreenClaim {
                ViewModelCache.shared.setOnScreen(thread.id, false)
                hasOnScreenClaim = false
            }
        }
    }

    private var composerBottomPadding: CGFloat {
        SideThreadPanelEnvironment.composerBottomCompensation(
            keyboardVisible: keyboardVisible,
            phoneCompact: phoneCompact
        )
    }

    private var header: some View {
        ZStack {
            Text(verbatim: SideThreadPanelDisplay.title(for: thread))
                .font(PsycheTypography.labelLarge)
                .foregroundStyle(PsycheColors.textPrimary)
                .lineLimit(1)
                .truncationMode(.middle)
                .padding(.horizontal, 88)
                .accessibilityAddTraits(.isHeader)

            HStack(spacing: 0) {
                Button(action: onClose) {
                    chromeButtonLabel(.close)
                }
                .buttonStyle(PsychePressableButtonStyle())
                .accessibilityLabel(Text("Close side thread"))

                Spacer(minLength: 0)

                Menu {
                    Button {
                        onRename(thread)
                    } label: {
                        PsycheLabel("Rename", icon: .pencil)
                    }
                    Button(role: .destructive) {
                        onArchive(thread)
                    } label: {
                        PsycheLabel("Archive", icon: .archiveBox)
                    }
                } label: {
                    chromeButtonLabel(.ellipsis)
                }
                .disabled(isArchiving)
                .accessibilityLabel(Text("Side thread options"))
            }
            .padding(.horizontal, PsycheSpacing.xs)
        }
        .frame(height: SideThreadPanelLayout.chromeHeight)
    }

    private func chromeButtonLabel(_ icon: PsycheIcon) -> some View {
        PsycheIconView(icon, size: 15)
            .foregroundStyle(PsycheColors.iconPrimary)
            .frame(width: 34, height: 34)
            .floatingGlassControl(in: Circle())
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
    }
}

/// Equatable wrapper around the embedded chat so the pager's per-frame track
/// movement does not re-evaluate AIChatView's large body; only the thread id
/// and the keyboard-driven bottom compensation change its content.
private struct EmbeddedSideThreadChat: View, Equatable {
    let sessionId: String
    let bottomPadding: CGFloat

    static func == (lhs: EmbeddedSideThreadChat, rhs: EmbeddedSideThreadChat) -> Bool {
        lhs.sessionId == rhs.sessionId && abs(lhs.bottomPadding - rhs.bottomPadding) < 0.01
    }

    var body: some View {
        AIChatView(sessionId: sessionId)
            .environment(\.chatPanelEmbedded, true)
            .padding(.bottom, bottomPadding)
    }
}
