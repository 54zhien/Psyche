import SwiftUI

/// The same three starting points work with long names, large text and a
/// single member. Each action prepares the composer and leaves sending to it.
struct RoomConversationStarters: View {
    let members: [BotProfile]
    let ask: (BotProfile?) -> Void
    let introduce: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            Button { ask(nil) } label: {
                row("Ask everyone", icon: "person.2", accessory: "arrow.up.right")
            }
            .accessibilityIdentifier("room.start.everyone")
            if members.count == 1, let bot = members.first {
                PsycheSettingsNovaDivider(leadingInset: 48)
                Button { ask(bot) } label: {
                    row("Ask @\(bot.name)", icon: "at", accessory: "arrow.up.right")
                }
                .accessibilityIdentifier("room.start.member")
            } else if members.count > 1 {
                PsycheSettingsNovaDivider(leadingInset: 48)
                Menu {
                    ForEach(members) { bot in
                        Button { ask(bot) } label: { Text(verbatim: bot.name) }
                    }
                } label: {
                    row("Choose a Bot to ask", icon: "at", accessory: "chevron.down")
                }
                .accessibilityIdentifier("room.start.member")
            }
            PsycheSettingsNovaDivider(leadingInset: 48)
            Button(action: introduce) {
                row("Introduce yourselves", icon: "bubble.left.and.bubble.right", accessory: "arrow.up.right")
            }
            .accessibilityIdentifier("room.start.introduction")
        }
        .buttonStyle(.plain)
        .frame(maxWidth: 350)
    }

    private func row(_ title: LocalizedStringKey, icon: String, accessory: String) -> some View {
        HStack(spacing: 12) {
            PsycheIconView(systemName: icon, size: 19)
                .foregroundStyle(PsycheColors.iconSecondary)
                .frame(width: 24)
                .accessibilityHidden(true)
            Text(title)
                .font(PsycheTypography.bodyMedium)
                .foregroundStyle(PsycheColors.textPrimary)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 2)
            PsycheIconView(systemName: accessory, size: 14)
                .foregroundStyle(PsycheColors.iconTertiary)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        .frame(minHeight: 52)
        .contentShape(Rectangle())
    }
}

extension RoomMentionDraft {
    mutating func appendRoomIntroduction(_ prompt: String) {
        if !text.hasSuffix(prompt) {
            if content.length > 0 { text += "\n" }
            text += prompt
        }
        selection = NSRange(location: content.length, length: 0)
    }
}
