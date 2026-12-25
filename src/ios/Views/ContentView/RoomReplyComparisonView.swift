import SwiftUI

extension RoomMentionDraft {
    /// Append without replacing the current text selection or flattening
    /// existing mention attachments. Sending is always a separate user action.
    mutating func appendComparisonPrompt(_ tag: RoomMentionAttachment, text followUp: String) {
        if content.length > 0 { text += "\n" }
        selection = NSRange(location: content.length, length: 0)
        insert(tag)
        text += followUp
        selection = NSRange(location: content.length, length: 0)
    }
}

struct RoomComparisonSelection: Identifiable {
    let id = UUID()
    let ids: [String]
}

/// Operates on the room's loaded, public Bot replies only. Choosing an answer
/// never sends a message. The caller inserts a follow-up into the existing draft.
struct RoomReplyComparisonView: View {
    let candidates: [BotRoomMessage]
    let canFollowUp: (BotRoomMessage) -> Bool
    let onFollowUp: (BotRoomMessage) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var selected: Set<String>
    @State private var choosing: Bool
    @State private var filter = ""
    @State private var sortByName = false

    init(candidates: [BotRoomMessage], initialIDs: [String],
         canFollowUp: @escaping (BotRoomMessage) -> Bool = { _ in true },
         onFollowUp: @escaping (BotRoomMessage) -> Void) {
        self.canFollowUp = canFollowUp
        self.candidates = candidates
        self.onFollowUp = onFollowUp
        _selected = State(initialValue: Set(initialIDs))
        _choosing = State(initialValue: initialIDs.isEmpty)
    }

    private var answers: [BotRoomMessage] {
        let matches = candidates.filter { message in
            selected.contains(message.id) &&
                (filter.isEmpty || message.senderName.localizedCaseInsensitiveContains(filter))
        }
        return sortByName ? matches.sorted {
            let order = $0.senderName.localizedCaseInsensitiveCompare($1.senderName)
            return order == .orderedSame ? $0.createdAt < $1.createdAt : order == .orderedAscending
        } : matches
    }

    var body: some View {
        NavigationStack {
            Group {
                if choosing {
                    List {
                        Section {
                            ForEach(candidates) { message in
                                Button {
                                    if selected.contains(message.id) {
                                        selected.remove(message.id)
                                    } else if selected.count < 8 {
                                        selected.insert(message.id)
                                    }
                                } label: {
                                    HStack(alignment: .top) {
                                        Image(systemName: selected.contains(message.id) ? "checkmark.circle.fill" : "circle")
                                        VStack(alignment: .leading, spacing: 4) {
                                            Text(verbatim: message.senderName).font(.headline)
                                            Text(verbatim: message.text).lineLimit(2).foregroundStyle(.secondary)
                                        }
                                    }
                                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityAddTraits(selected.contains(message.id) ? [.isSelected] : [])
                                .accessibilityIdentifier("psyche-ui-room-select-\(message.id)")
                                .sessionMenuRow()
                            }
                        } footer: {
                            Text("Select up to 8 answers from this room.")
                        }
                    }
                    .sessionMenuCanvas()
                    .safeAreaInset(edge: .bottom) {
                        Button { filter = ""; choosing = false } label: {
                            Text("Compare selected answers")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(selected.count < 2)
                        .accessibilityIdentifier("psyche-ui-room-compare")
                        .padding()
                        .background(.bar)
                    }
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 16) {
                            HStack {
                                Button("Choose answers") { choosing = true }
                                Spacer()
                                Menu {
                                    Button("Original order") { sortByName = false }
                                    Button("Bot name") { sortByName = true }
                                } label: {
                                    Label("Sort", systemImage: "arrow.up.arrow.down")
                                }
                            }
                            TextField("Filter by Bot name", text: $filter)
                                .textFieldStyle(.roundedBorder)
                            ForEach(answers) { message in
                                VStack(alignment: .leading, spacing: 10) {
                                    Text(verbatim: message.senderName).font(.headline)
                                    PsycheUIResponse(text: message.text, scope: "room:\(message.roomId):\(message.id)") { fallback in
                                        Text(verbatim: fallback)
                                            .textSelection(.enabled)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                    }
                                    Button {
                                        onFollowUp(message)
                                        dismiss()
                                    } label: {
                                        Label("Draft a follow-up", systemImage: "arrowshape.turn.up.right")
                                    }
                                    .buttonStyle(.bordered)
                                    .disabled(!canFollowUp(message))
                                    .accessibilityIdentifier("psyche-ui-room-ask-\(message.id)")
                                }
                                .padding(16)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .psycheSettingsCapsulePill()
                            }
                        }
                        .padding()
                    }
                }
            }
            .navigationTitle("Compare answers")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}
