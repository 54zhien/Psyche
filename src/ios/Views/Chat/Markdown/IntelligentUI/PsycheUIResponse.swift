import SwiftUI
import Combine

/// Shared by the live chat and the group transcript. The original Markdown
/// renderer stays the only path for untagged prose, invalid or unsupported data.
struct PsycheUIResponse<Markdown: View>: View {
    let text: String
    let scope: String
    let precedingCards: Int
    var streaming = false
    var onResize: (() -> Void)?
    @ViewBuilder var markdown: (String) -> Markdown

    init(text: String, scope: String, precedingCards: Int = 0, streaming: Bool = false, onResize: (() -> Void)? = nil,
         @ViewBuilder markdown: @escaping (String) -> Markdown) {
        self.text = text
        self.scope = scope
        self.precedingCards = precedingCards
        self.streaming = streaming
        self.onResize = onResize
        self.markdown = markdown
    }

    @AppStorage(PsycheUIOptions.key) private var enabled = false
    @State private var original = false
    @State private var showList = false

    var body: some View {
        if enabled, PsycheUIParser.candidate(text) {
            interactiveResponse
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: Int.self) { geometry in
                    Int(geometry.size.height.rounded(.up))
                } action: { _ in
                    onResize?()
                }
        } else {
            markdown(text)
        }
    }

    @ViewBuilder private var interactiveResponse: some View {
        let parts = PsycheUIParser.parts(text, streaming: streaming)
        if parts.count == 1, case .markdown = parts[0] {
            markdownWithOptionalList
        } else {
            VStack(alignment: .leading, spacing: 10) {
                if original {
                    markdown(text)
                } else {
                    ForEach(parts.indices, id: \.self) { index in
                        switch parts[index] {
                        case .markdown(let value):
                            markdown(value)
                        case .pending:
                            HStack(spacing: 8) {
                                ProgressView().controlSize(.small)
                                Text("Preparing interactive reply…")
                            }.font(.footnote).foregroundStyle(.secondary)
                        case .card(let card, let json):
                            let ordinal = precedingCards + PsycheUIParser.cardCount(parts.prefix(index))
                            localCard(card, index: ordinal, payload: json)
                        }
                    }
                }
                if !streaming {
                    Button {
                        original.toggle()
                    } label: {
                        if original { PsycheLabel("Show interactive reply", systemName: "square.grid.2x2") }
                        else { PsycheLabel("Show original reply", systemName: "text.alignleft") }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("psyche-ui-original")
                }
            }
        }
    }

    @ViewBuilder private var markdownWithOptionalList: some View {
        if !streaming, let list = PsycheUIParser.checklist(text, title: String(localized: "Checklist")) {
            VStack(alignment: .leading, spacing: 8) {
                if showList { localCard(list, index: 0, payload: list.items.map(\.label).joined(separator: "\n")) }
                else { markdown(text) }
                Button {
                    showList.toggle()
                } label: {
                    if showList { PsycheLabel("Show original reply", systemName: "text.alignleft") }
                    else { PsycheLabel("Make interactive checklist", icon: .checkboxCheckedFilled) }
                }
                .buttonStyle(.plain)
                .font(.footnote)
                .foregroundStyle(.tint)
                .accessibilityIdentifier("psyche-ui-markdown-checklist")
            }
        } else {
            markdown(text)
        }
    }

    private func localCard(_ card: PsycheUICard, index: Int, payload: String) -> some View {
        let key = PsycheUIStateStore.identity(scope: scope, index: index, payload: payload)
        return PsycheUILocalCard(card: card, key: key, persistent: !scope.isEmpty)
            .id(key)
    }
}

private struct PsycheUILocalCard: View {
    private static let stateChanged = Notification.Name("PsycheUIStateDidChange")
    let card: PsycheUICard
    let key: String
    let persistent: Bool
    @Environment(\.scenePhase) private var phase
    @State private var state: PsycheUIState

    init(card: PsycheUICard, key: String, persistent: Bool) {
        self.card = card
        self.key = key
        self.persistent = persistent
        _state = State(initialValue: persistent ? PsycheUIStateStore.shared.value(for: key, card: card) : .init())
    }

    var body: some View {
        PsycheUICardView(card: card, state: Binding(
            get: { state },
            set: { next in
                state = next
                if persistent {
                    PsycheUIStateStore.shared.update(next, for: key)
                    NotificationCenter.default.post(name: Self.stateChanged, object: key)
                }
            }
        ))
        // A room answer can be visible both in the transcript and its comparison sheet.
        .onReceive(NotificationCenter.default.publisher(for: Self.stateChanged)) { change in
            guard persistent, change.object as? String == key else { return }
            let latest = PsycheUIStateStore.shared.value(for: key, card: card)
            if latest != state { state = latest }
        }
        .onChange(of: phase) { next in
            if persistent && next != .active { PsycheUIStateStore.shared.flush() }
        }
    }
}
