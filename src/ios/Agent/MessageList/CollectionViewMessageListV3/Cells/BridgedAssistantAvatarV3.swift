import SwiftUI

/// The former heading action now lives on the last bubble's avatar.
struct BridgedAssistantAvatarV3: View {
    let name: String
    let botID: String?
    let activity: BloubActivity
    let messageID: UUID
    @ObservedObject var playback: ReplyPlayback
    let onOpenSoulSettings: (() -> Void)?

    var body: some View {
        let mode: BloubActivity = playback.messageID == messageID && playback.phase == .playing ? .play : activity
        Button {
            onOpenSoulSettings?()
        } label: {
            Color.clear
                .frame(width: BotBubbleMetrics.avatarSize, height: BotBubbleMetrics.avatarSize)
                .overlay {
                    BloubAvatar(name: name, size: BotBubbleMetrics.avatarSize, botID: botID,
                                activity: mode, live: mode != .idle)
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(AppLocalized("Open Soul settings"))
        .accessibilityValue(name)
        .accessibilityHint(AppLocalized("Change the assistant's name and personality"))
        .accessibilityIdentifier("assistantAvatar")
    }
}
