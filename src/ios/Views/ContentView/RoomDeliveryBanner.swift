import SwiftUI

extension RoomDelivery {
    var explanation: String {
        switch state {
        case .interrupted: return AppLocalized("Interrupted. Check what was completed before retrying.")
        case .unstarted: return AppLocalized("This message was saved but hasn't been processed.")
        case .failed: return note.isEmpty ? AppLocalized("I couldn't answer this message. Please try again.") : note
        case .queued: return AppLocalized("Queued for the next turn")
        case .running: return AppLocalized("In progress")
        }
    }
}

/// The same rows drive this banner, the room filter and the inbox. Running
/// turns already have the live speaker control.
struct RoomDeliveryBanner: View {
    let room: BotRoom
    @State private var selected: RoomDelivery?
    @State private var original = ""
    @ObservedObject private var bots = BotStore.shared

    var body: some View {
        let pending = room.deliveries.filter(\.needsAttention)
        if let first = pending.first {
            HStack(spacing: 10) {
                Image(systemName: "exclamationmark.circle").foregroundStyle(PsycheColors.statusErrorText)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: bots.bot(id: first.botId)?.name ?? AppLocalized("Bot"))
                        .font(.caption.bold())
                    Text(verbatim: first.explanation).font(.footnote).lineLimit(3)
                }
                Spacer(minLength: 0)
                if pending.count > 1 {
                    Menu {
                        ForEach(pending) { item in
                            Button { review(item) } label: {
                                Text(verbatim: (bots.bot(id: item.botId)?.name ?? AppLocalized("Bot")) + " · " +
                                    item.createdAt.formatted(date: .abbreviated, time: .standard))
                            }
                        }
                    } label: { Text("Review (\(pending.count))") }
                } else {
                    Button("Review") { review(first) }
                }
            }
            .padding(12)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
            .alert("Review room task", isPresented: Binding(
                get: { selected != nil }, set: { if !$0 { selected = nil } }
            ), presenting: selected) { item in
                Button(item.state == .unstarted ? AppLocalized("Continue") : AppLocalized("Retry")) {
                    Task { await BotRoomOrchestrator.shared.retry(item) }
                }
                Button("Dismiss", role: .destructive) {
                    Task {
                        await ChatStore.shared.dismissRoomDelivery(item)
                        await BotRoomStore.shared.reload()
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: { item in
                Text(verbatim: [original, item.explanation,
                    AppLocalized("Check previous actions before continuing. Retrying can repeat them.")]
                    .filter { !$0.isEmpty }.joined(separator: "\n\n"))
            }
        } else if room.deliveries.contains(where: { $0.state == .queued }) {
            Text("Queued for the next turn").font(.caption).foregroundStyle(.secondary)
        }
    }

    private func review(_ item: RoomDelivery) {
        Task {
            let message = await ChatStore.shared.roomTrigger(roomId: item.roomId, messageId: item.messageId)
            original = String((message?.text ?? "").prefix(240))
            selected = item
        }
    }
}
