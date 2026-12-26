import SwiftUI

/// The former heading action now lives on the last bubble's avatar.
struct BridgedAssistantAvatarV3: View {
    @ObservedObject private var bots = BotStore.shared
    let name: String
    let botID: String?
    @ObservedObject var work: BotWorkMotion
    let messageID: UUID
    @ObservedObject var playback: ReplyPlayback
    let isActive: Bool
    let onOpenSoulSettings: (() -> Void)?

    var body: some View {
        let profile = botID.flatMap { bots.bot(id: $0) }
        let mode: BloubActivity = !isActive ? .idle :
            (playback.messageID == messageID && playback.phase == .playing ? .play : work.phase)
        Button {
            onOpenSoulSettings?()
        } label: {
            Color.clear
                .frame(width: BotBubbleMetrics.avatarSize, height: BotBubbleMetrics.avatarSize)
                .overlay {
                    BloubAvatar(name: name, size: BotBubbleMetrics.avatarSize, botID: botID,
                                activity: mode, live: mode != .idle || (isActive && profile?.flatShape.olympusShape != nil),
                                shape: profile?.flatShape,
                                expression: profile?.flatExpression, hex: profile?.flatColor)
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(botID == nil ? AppLocalized("Open Soul settings") : AppLocalized("Edit Bot"))
        .accessibilityValue(name)
        .accessibilityHint(Text(verbatim: botID == nil ? AppLocalized("Change the assistant's name and personality") : ""))
        .accessibilityIdentifier("assistantAvatar")
    }
}
