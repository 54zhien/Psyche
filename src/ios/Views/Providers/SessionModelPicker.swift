import SwiftUI

private let pickerLog = AppLogger(category: "ModelPicker")

/// In-session model picker — thin wrapper around `UnifiedModelPicker` that adds
/// session binding logic and the non-text-output confirmation alert.
struct SessionModelPicker: View {
    let sessionId: String?
    var ensureSessionId: (() async -> String)?
    @ObservedObject private var store = ProviderConfigStore.shared
    @Environment(\.dismiss) private var dismiss
    @State private var pendingNonTextOutput: PendingSelection?

    private struct PendingSelection: Identifiable {
        let id = UUID()
        let entry: ModelEntry
        let modalityLabel: String
    }

    init(sessionId: String?, ensureSessionId: (() async -> String)? = nil) {
        self.sessionId = sessionId
        self.ensureSessionId = ensureSessionId
    }

    private var currentEntryId: String? {
        if let sid = sessionId, let binding = store.binding(for: sid) {
            return store.entry(for: binding.primarySource.preferredReference)?.id
        }
        return store.defaultPrimaryEntry?.id
    }

    var body: some View {
        UnifiedModelPicker(config: .init(
            title: "Choose Model",
            mode: .single,
            chrome: .settings,
            dismissOnSelect: false,
            currentEntryId: { [self] in currentEntryId },
            onSelect: { entry in handleEntryTap(entry) }
        ))
        .alert(
            AppLocalized("This model may not work as an Agent"),
            isPresented: Binding(
                get: { pendingNonTextOutput != nil },
                set: { if !$0 { pendingNonTextOutput = nil } }
            ),
            presenting: pendingNonTextOutput
        ) { selection in
            Button(AppLocalized("Choose another model"), role: .cancel) {
                pendingNonTextOutput = nil
            }
            Button(AppLocalized("Use anyway")) {
                let entry = selection.entry
                pendingNonTextOutput = nil
                bindToEntry(entry)
            }
        } message: { selection in
            Text(AppLocalized("\(selection.entry.model.displayName) outputs \(selection.modalityLabel) and usually can't drive an Agent task. Pick a text-output model for the session, or add this model to Available Models in Agent Loop so the agent can call it via psyche-model-use when it needs to generate \(selection.modalityLabel)."))
        }
    }

    // MARK: - Non-text output guard

    private func nonTextOutputLabel(for model: LLMModel) -> String? {
        guard let modality = model.modalityOverride else { return nil }
        if modality.contains(.imageOutput) { return AppLocalized("image") }
        if modality.contains(.audioOutput) { return AppLocalized("audio") }
        if modality.contains(.videoOutput) { return AppLocalized("video") }
        return nil
    }

    private func handleEntryTap(_ entry: ModelEntry) {
        if let label = nonTextOutputLabel(for: entry.model) {
            pendingNonTextOutput = PendingSelection(entry: entry, modalityLabel: label)
            return
        }
        bindToEntry(entry)
    }

    private func resolveSessionId() async -> String? {
        if let sid = sessionId { return sid }
        return await ensureSessionId?()
    }

    private func bindToEntry(_ entry: ModelEntry) {
        Task {
            guard let sid = await resolveSessionId() else { return }
            let source = entry.sessionSource
            let existing = store.binding(for: sid)
            let binding = SessionModelBinding(
                sessionId: sid,
                primarySource: source,
                subModelSource: existing?.subModelSource
            )
            store.setBinding(binding, for: sid)
            let info: [String: Any] = ["sessionId": sid]
            NotificationCenter.default.post(
                name: .sessionModelBindingChanged,
                object: nil,
                userInfo: info
            )
            await ChatStore.shared.updateSessionModelId(sid, modelId: entry.model.id)
            dismiss()
        }
    }
}

// MARK: - Compact Display Helper

@MainActor
struct SessionModelDisplay {
    let store: ProviderConfigStore
    private func entry(for sessionId: String?) -> ModelEntry? {
        if let sessionId, let binding = store.binding(for: sessionId) {
            return store.entry(for: binding.primarySource.preferredReference)
        }
        return store.defaultPrimaryEntry
    }

    func displayName(for sessionId: String?) -> String {
        entry(for: sessionId)?.model.displayName ?? AppLocalized("No model selected")
    }

    func resolvedDetail(for sessionId: String?) -> (providerLabel: String, modelName: String)? {
        guard let entry = entry(for: sessionId),
              let instance = store.instance(for: entry.providerInstanceId) else { return nil }
        return (instance.label, entry.model.displayName)
    }

    func resolvedInstanceAndModel(for sessionId: String?) -> (instance: ProviderInstance, modelId: String)? {
        guard let entry = entry(for: sessionId),
              let instance = store.instance(for: entry.providerInstanceId) else { return nil }
        return (instance, entry.model.id)
    }
}
