import SwiftUI

/// Only the current speaker is running. The rest have accepted work in the
/// room queue. The expanded list exposes that distinction without an extra bar.
struct RoomReplyIndicator: View {
    let participants: [BotProfile]
    let speakerID: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var expanded = false

    var body: some View {
        VStack(spacing: 6) {
            if expanded {
                ScrollView(.vertical, showsIndicators: participants.count > 4) {
                    VStack(spacing: 6) {
                        ForEach(participants) { bot in
                            HStack(spacing: 7) {
                                portrait(bot)
                                Text(verbatim: bot.name).lineLimit(1)
                                if bot.id == speakerID {
                                    LoadingDotsView(dotSize: 4)
                                } else {
                                    Text("Queued").font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            .font(PsycheTypography.labelLarge)
                            .padding(.leading, 10).padding(.trailing, 14)
                            .frame(minHeight: 44)
                            .modifier(PsycheFloatingGlassSurface(shape: Capsule()))
                            .accessibilityElement(children: .combine)
                            .accessibilityIdentifier("room.reply." + bot.id)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 3)
                }
                .frame(height: CGFloat(min(4, participants.count)) * 50)
                .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            }
            HStack(spacing: 8) {
                if !participants.isEmpty {
                    portraits
                }
                Text("Replying").font(PsycheTypography.labelLarge).lineLimit(1)
                LoadingDotsView(dotSize: 4.5)
            }
            .foregroundStyle(PsycheColors.textPrimary)
            .padding(.leading, 13).padding(.trailing, 17)
            .frame(minHeight: 48)
            .modifier(PsycheFloatingGlassSurface(shape: Capsule(), interactive: true))
            .contentShape(Capsule())
            .onLongPressGesture(minimumDuration: 0.35, perform: toggle)
            .onTapGesture { if expanded { toggle() } }
            .accessibilityElement(children: .combine)
            .accessibilityHint(Text("Hold to see who's replying"))
            .accessibilityAction(named: Text("Show participants"), toggle)
            .accessibilityIdentifier("room.reply.status")
        }
        .frame(maxWidth: .infinity)
        .onChange(of: participants.isEmpty) { if $0 { expanded = false } }
    }

    private func toggle() {
        guard !participants.isEmpty else { return }
        withAnimation(reduceMotion ? nil : .spring(response: 0.32, dampingFraction: 0.87)) {
            expanded.toggle()
        }
    }

    private var portraits: some View {
        let visible = Array(participants.prefix(4))
        return HStack(spacing: -8) {
            ForEach(visible) { bot in
                // Erase the exact silhouette and its rim from earlier portraits
                // before drawing this one. The glass underneath stays visible.
                ZStack {
                    portrait(bot, rim: 2.5).blendMode(.destinationOut)
                    portrait(bot)
                }
            }
            if participants.count > visible.count {
                Text(verbatim: "+\(participants.count - visible.count)")
                    .font(.caption.bold())
                    .padding(.leading, 10)
            }
        }
        .compositingGroup()
    }

    private func portrait(_ bot: BotProfile, rim: CGFloat = 0) -> some View {
        BloubAvatar(name: bot.name, size: 27, botID: bot.id, ringColor: .black, ringWidth: rim,
                    live: false, shape: bot.flatShape, expression: bot.flatExpression, hex: bot.flatColor)
    }
}
