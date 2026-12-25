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
    @State private var hidden = Set<RoomDelivery.ID>()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject private var bots = BotStore.shared

    var body: some View {
        notices.onChange(of: room.deliveries) { deliveries in
            // A retry keeps its delivery ID. Let a new failure show again.
            hidden.formIntersection(deliveries.filter(\.needsAttention).map(\.id))
        }
    }

    @ViewBuilder
    private var notices: some View {
        // Storage orders deliveries oldest first. A previous failure must
        // not mask the outcome of the message the user just sent.
        let pending = room.deliveries.reversed().filter { $0.needsAttention && !hidden.contains($0.id) }
        if let first = pending.first {
            HStack(spacing: 8) {
                PsycheIconView(.warning, size: 20)
                    .foregroundStyle(PsycheColors.statusErrorText)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: bots.bot(id: first.botId)?.name ?? AppLocalized("Bot"))
                        .font(.footnote.weight(.semibold))
                        .lineLimit(1)
                    Text(verbatim: first.explanation).font(.footnote).lineLimit(2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)
                if pending.count > 1 {
                    Menu {
                        ForEach(pending) { item in
                            Button { review(item) } label: {
                                Text(verbatim: (bots.bot(id: item.botId)?.name ?? AppLocalized("Bot")) + " · " +
                                    item.createdAt.formatted(date: .abbreviated, time: .standard))
                            }
                        }
                    } label: {
                        Text("Review (\(pending.count))")
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                } else {
                    Button { review(first) } label: {
                        Text("Review")
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                }
                // Close just this notice for this visit. Only the explicit
                // Dismiss action in Review discards a recoverable task.
                Button {
                    withAnimation(PsycheMotion.resolved(PsycheMotion.quick, reduceMotion: reduceMotion)) {
                        _ = hidden.insert(first.id)
                    }
                } label: {
                    PsycheIconView(.close, size: 20)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel(Text("Close"))
                .accessibilityIdentifier("room.delivery.close")
            }
            .font(.footnote.weight(.semibold))
            .foregroundStyle(PsycheColors.textPrimary)
            .buttonStyle(.plain)
            .padding(.vertical, PsycheSpacing.xs)
            .padding(.leading, PsycheSpacing.lg)
            .padding(.trailing, PsycheSpacing.xs)
            .modifier(PsycheFloatingGlassSurface(shape: Capsule(), interactive: false))
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("room.delivery")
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
