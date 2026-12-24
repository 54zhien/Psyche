import SwiftUI

/// The former heading action now lives on the last bubble's avatar.
struct BridgedAssistantAvatarV3: View {
    let name: String
    let botID: String?
    let onOpenSoulSettings: (() -> Void)?

    var body: some View {
        Button {
            onOpenSoulSettings?()
        } label: {
            Color.clear
                .frame(width: BotBubbleMetrics.avatarSize, height: BotBubbleMetrics.avatarSize)
                .overlay {
                    BloubAvatar(name: name, size: BotBubbleMetrics.avatarSize, botID: botID,
                                ringWidth: BotBubbleMetrics.avatarRingWidth, live: false)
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
