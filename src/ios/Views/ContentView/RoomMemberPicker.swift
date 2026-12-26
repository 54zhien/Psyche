import SwiftUI
import UIKit

enum RoomPickerSelectionPolicy {
    static func removesSelection(text: String, hasMarkedText: Bool) -> Bool {
        text.isEmpty && !hasMarkedText
    }
}

/// Group membership is scoped to the new room. A Bot can be in any number of rooms.
struct RoomMemberPicker: View {
    let onCreated: (BotRoom) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject private var botStore = BotStore.shared
    @State private var selected: [String] = []
    @State private var query = ""
    @State private var saving = false
    @State private var failure: String?
    @Environment(\.scenePhase) private var scenePhase
    @State private var appeared = false
    @State private var requestedInitialFocus = false
    @State private var focused = false

    private var members: [BotProfile] {
        selected.compactMap { botStore.bot(id: $0) }.filter { !$0.isPrivate }
    }

    private var matches: [BotProfile] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return botStore.bots.filter { !$0.isPrivate && (term.isEmpty || $0.name.localizedStandardContains(term)) }
    }

    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 8) {
                Button { dismiss() } label: {
                    PsycheIconView(.chevronLeft)
                        .frame(width: 44, height: 44)
                        .modifier(PsycheFloatingGlassSurface(shape: Circle(), interactive: true))
                }
                .accessibilityLabel(Text("Cancel"))
                selectionField
                if members.count >= 2 {
                    Button {
                        Task { await create() }
                    } label: {
                        Text("Create")
                            .font(.body.weight(.semibold))
                            .fixedSize()
                            .padding(.horizontal, 16)
                            .frame(height: 46)
                            .foregroundStyle(PsycheColors.glassAction)
                            .modifier(PsycheFloatingGlassSurface(shape: Capsule()))
                    }
                    .accessibilityIdentifier("room.create")
                    .transition(.scale(scale: 0.6, anchor: .leading).combined(with: .opacity))
                }
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 14)
            .padding(.top, 6)
            if let failure {
                Text(verbatim: failure).foregroundStyle(PsycheColors.statusErrorText)
                    .padding(.horizontal)
            }
            ScrollView {
                LazyVStack(spacing: 0) {
                    let results = matches
                    Text("Available Bots")
                        .settingsNovaHeading()
                        .padding(.horizontal, 18)
                        .padding(.top, 12)
                        .padding(.bottom, 8)
                    if results.isEmpty {
                        Text(LocalizedStringKey(query.isEmpty ? "No available Bots" : "No matches"))
                            .foregroundStyle(PsycheColors.textSecondary)
                            .padding(.top, 36)
                    }
                    ForEach(results) { bot in
                        memberRow(bot)
                        if bot.id != results.last?.id {
                            PsycheSettingsNovaDivider(leadingInset: 78)
                                .padding(.trailing, 18)
                        }
                    }
                }
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .background(PsycheSettingsCanvas())
        .environment(\.psycheSettingsSectionGap, PsycheMetrics.Settings.sectionGap)
        .toolbar(.hidden, for: .navigationBar)
        .disabled(saving)
        // The field needs an active window and a finished navigation transition.
        // Never steal focus again after the user dismisses the keyboard.
        .background(ViewWillDisappearHook(action: {
            appeared = false
            focused = false
        }, onDidAppear: {
            appeared = true
        }))
        .onChange(of: appeared && scenePhase == .active) { ready in
            guard ready, !requestedInitialFocus else { return }
            requestedInitialFocus = true
            focused = true
        }
    }

    private var selectionField: some View {
        ScrollViewReader { proxy in
            GeometryReader { geometry in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        if members.isEmpty {
                            PsycheIconView(systemName: "magnifyingglass", size: PsycheIconMetrics.compact)
                                .foregroundStyle(PsycheColors.textSecondary)
                                .padding(.leading, 6)
                        }
                        ForEach(members) { bot in
                            Button { toggle(bot) } label: {
                                HStack(spacing: 4) {
                                    portrait(bot, size: 26)
                                    Text(verbatim: bot.name).lineLimit(1).frame(maxWidth: 100)
                                    PsycheIconView(systemName: "xmark", size: 14)
                                }
                                .font(.subheadline.weight(.medium))
                                .padding(.leading, 4)
                                .padding(.trailing, 8)
                                .frame(height: 36)
                                .modifier(PsycheFloatingGlassSurface(shape: Capsule()))
                                .frame(height: 44)
                            }
                            .accessibilityIdentifier("room.remove." + bot.id)
                            .accessibilityLabel(Text("Remove from selection") + Text(verbatim: " " + bot.name))
                        }
                        RoomPickerSearchField(text: $query, focused: $focused,
                            placeholder: members.isEmpty ? AppLocalized("Search Bots") : "",
                            onEmptyBackspace: removeLastSelection,
                            onSubmit: {
                                let results = matches
                                if results.count == 1, let first = results.first, !selected.contains(first.id) {
                                    toggle(first)
                                }
                            })
                            .frame(width: members.isEmpty ? max(70, geometry.size.width - 52)
                                   : (query.isEmpty ? 30 : max(90, geometry.size.width * 0.55)))
                            .frame(height: 48)
                            .accessibilityIdentifier("room.search")
                            .id("room.search")
                    }
                    .padding(.horizontal, 8)
                }
                .scrollDismissesKeyboard(.never)
                .onChange(of: selected) { _ in
                    proxy.scrollTo("room.search", anchor: .trailing)
                }
                .onChange(of: query.isEmpty) { empty in
                    if !empty { proxy.scrollTo("room.search", anchor: .trailing) }
                }
                .onChange(of: focused) { hasFocus in
                    if hasFocus { proxy.scrollTo("room.search", anchor: .trailing) }
                }
            }
        }
        .frame(height: 48)
        .clipShape(Capsule())
        .modifier(PsycheFloatingGlassSurface(shape: Capsule(), interactive: false))
        .contentShape(Capsule())
        .onTapGesture { focused = true }
    }

    private func memberRow(_ bot: BotProfile) -> some View {
        let chosen = selected.contains(bot.id)
        return Button { toggle(bot) } label: {
            HStack(spacing: 12) {
                portrait(bot, size: 48)
                Text(verbatim: bot.name).font(.body.weight(.medium)).lineLimit(1)
                Spacer()
                PsycheIconView(chosen ? .checkCircleFilled : .circle, size: 22)
                    .foregroundStyle(chosen ? PsycheColors.textAccent : PsycheColors.iconTertiary)
            }
            .padding(.horizontal, 18)
            .frame(minHeight: 64)
            .contentShape(Rectangle())
        }
        .buttonStyle(PsychePressableButtonStyle())
        .accessibilityIdentifier("room.member." + bot.id)
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }

    private func portrait(_ bot: BotProfile, size: CGFloat) -> some View {
        BloubAvatar(name: bot.name, size: size, live: false,
                    shape: bot.flatShape, expression: bot.flatExpression, hex: bot.flatColor)
    }

    private func toggle(_ bot: BotProfile) {
        failure = nil
        withAnimation(PsycheMotion.resolved(.spring(response: 0.28, dampingFraction: 0.84),
                                            reduceMotion: reduceMotion)) {
            if let i = selected.firstIndex(of: bot.id) {
                selected.remove(at: i)
            } else {
                selected.append(bot.id)
                query = ""
            }
        }
        focused = true
    }

    private func removeLastSelection() {
        guard !selected.isEmpty else { return }
        failure = nil
        withAnimation(PsycheMotion.resolved(.spring(response: 0.28, dampingFraction: 0.84),
                                            reduceMotion: reduceMotion)) {
            _ = selected.popLast()
        }
    }

    private func create() async {
        let bots = members
        guard !saving, bots.count >= 2 else { return }
        saving = true
        defer { saving = false }
        let title = bots.map(\.name).joined(separator: "、").prefix(BotRoomValidator.maxRoomNameLength)
        let result = await BotRoomStore.shared.createGroupRoom(name: String(title), topic: "", memberBotIds: bots.map(\.id))
        switch result {
        case .success(let room):
            focused = false
            onCreated(room)
        case .failure(let error):
            failure = error.localizedDescription
        }
    }
}

/// UIKit exposes deletion on an empty field and marked text from input methods.
private struct RoomPickerSearchField: UIViewRepresentable {
    @Binding var text: String
    @Binding var focused: Bool
    let placeholder: String
    let onEmptyBackspace: () -> Void
    let onSubmit: () -> Void

    final class Field: UITextField {
        var onEmptyBackspace: (() -> Void)?
        override func deleteBackward() {
            if RoomPickerSelectionPolicy.removesSelection(text: text ?? "", hasMarkedText: markedTextRange != nil) {
                onEmptyBackspace?()
            } else {
                super.deleteBackward()
            }
        }
    }

    final class Coordinator: NSObject, UITextFieldDelegate {
        var parent: RoomPickerSearchField
        init(_ parent: RoomPickerSearchField) { self.parent = parent }
        @objc func changed(_ field: UITextField) {
            guard field.markedTextRange == nil else { return }
            parent.text = field.text ?? ""
        }
        func textFieldDidChangeSelection(_ textField: UITextField) {
            DispatchQueue.main.async { [weak self, weak textField] in
                guard let self, let textField, textField.markedTextRange == nil else { return }
                self.changed(textField)
            }
        }
        func textFieldDidBeginEditing(_ textField: UITextField) { parent.focused = true }
        func textFieldDidEndEditing(_ textField: UITextField) { parent.focused = false }
        func textFieldShouldReturn(_ textField: UITextField) -> Bool {
            guard textField.markedTextRange == nil else { return true }
            parent.text = textField.text ?? ""
            parent.onSubmit()
            return false
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIView(context: Context) -> Field {
        let field = Field()
        field.delegate = context.coordinator
        field.addTarget(context.coordinator, action: #selector(Coordinator.changed(_:)), for: .editingChanged)
        field.autocorrectionType = .no
        field.returnKeyType = .search
        field.font = .preferredFont(forTextStyle: .subheadline)
        field.textColor = UIColor(PsycheColors.textPrimary)
        field.accessibilityLabel = AppLocalized("Search Bots")
        field.accessibilityIdentifier = "room.search"
        return field
    }
    func updateUIView(_ field: Field, context: Context) {
        context.coordinator.parent = self
        field.placeholder = placeholder
        field.onEmptyBackspace = onEmptyBackspace
        if field.markedTextRange == nil && field.text != text { field.text = text }
        if focused && !field.isFirstResponder {
            DispatchQueue.main.async { [weak field] in
                guard let field, field.window != nil, !field.isFirstResponder else { return }
                field.becomeFirstResponder()
            }
        } else if !focused && field.isFirstResponder {
            DispatchQueue.main.async { [weak field] in field?.resignFirstResponder() }
        }
    }
}
