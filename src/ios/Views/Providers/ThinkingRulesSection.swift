import SwiftUI

/// Phase 2 §3 - the Thinking Rules section on a provider's detail page.
struct ThinkingRulesSection: View {
    let instanceId: String
    /// A representative model id, used for the "which rule wins" preview.
    let sampleModelId: String?

    @Binding var editorRequest: ThinkingRuleEditorRequest?

    /// Re-read on every render so the notice tracks the Chat Completions / Responses API picker on this
    /// same screen live, rather than freezing whatever was true when the page opened.
    @ObservedObject private var store = ProviderConfigStore.shared

    @State private var userRules: [ThinkingRule] = []
    @State private var builtInRules: [ThinkingRule] = []
    @State private var showBuiltIns = false
    @State private var didLoad = false

    /// Whether custom rules can actually affect this provider's requests.
    private var supportsCustomRules: Bool {
        guard let instance = store.instance(for: instanceId) else { return false }
        switch instance.providerType {
        case .anthropic, .gemini, .antigravity, .openAIResponses:
            return false
        default:
            if instance.credentialType == .oauth && instance.effectiveCustomBaseURL == nil {
                return false
            }
            return true
        }
    }

    var body: some View {
        if supportsCustomRules {
            ruleListSection
        } else {
            unsupportedNoticeSection
        }
    }

    /// Shown instead of the rule list when this provider's requests never consult the resolver.
    private var unsupportedNoticeSection: some View {
        Section {
            HStack(alignment: .firstTextBaseline, spacing: PsycheSpacing.sm) {
                PsycheIconView(systemName: "info.circle")
                    .foregroundStyle(PsycheColors.iconSecondary)
                    .accessibilityHidden(true)
                Text("This provider uses an official protocol, so its thinking parameters are maintained by Psyche. Custom rules apply to OpenAI-compatible providers on the Chat Completions API.")
                    .font(PsycheTypography.sectionHeader)
                    .foregroundStyle(PsycheColors.textSecondary)
            }
            .psycheSettingsFlatRow()
        } header: {
            Text("Thinking Rules")
                .psycheSectionHeaderText()
        }
    }

    private var ruleListSection: some View {
        Section {
            ForEach(userRules) { rule in
                Button {
                    editorRequest = .init(rule: rule, isNew: false)
                } label: {
                    ruleRow(rule, isBuiltIn: false)
                }
                .buttonStyle(.plain)
                .psycheSettingsFlatRow()
            }
            .onDelete(perform: deleteUserRules)
            .onMove(perform: moveUserRules)

            DisclosureGroup(isExpanded: $showBuiltIns) {
                ForEach(builtInRules) { rule in
                    Button {
                        editorRequest = .init(rule: rule, isNew: true)
                    } label: {
                        ruleRow(rule, isBuiltIn: true)
                    }
                    .buttonStyle(.plain)
                    .psycheSettingsFlatRow()
                }
            } label: {
                HStack(spacing: PsycheSpacing.xsPlus) {
                    PsycheIconView(systemName: "lock.fill")
                        .font(PsycheTypography.bodySmall)
                        .foregroundStyle(PsycheColors.iconSecondary)
                        .accessibilityHidden(true)
                    Text("Default rules")
                        .font(PsycheTypography.bodyLarge)
                        .foregroundStyle(PsycheColors.textPrimary)
                    Text("\(builtInRules.count)")
                        .font(PsycheTypography.bodySmall.monospacedDigit())
                        .padding(.horizontal, PsycheSpacing.xsPlus)
                        .padding(.vertical, PsycheSpacing.xxs)
                        .background(PsycheColors.bgSecondary, in: Capsule())
                        .foregroundStyle(PsycheColors.textSecondary)
                }
            }
            .psycheSettingsFlatRow()

            Button {
                editorRequest = .init(rule: nil, isNew: true)
            } label: {
                PsycheLabel("Add Rule", icon: .plusCircle, iconSize: 18)
                    .font(PsycheTypography.bodyLarge)
                    .foregroundStyle(PsycheColors.textAccent)
            }
            .psycheSettingsFlatRow()
        } header: {
            HStack {
                Text("Thinking Rules")
                    .psycheSectionHeaderText()
                Spacer()
                if !userRules.isEmpty {
                    EditButton().font(PsycheTypography.bodySmall)
                }
            }
        } footer: {
            VStack(alignment: .leading, spacing: PsycheSpacing.xs) {
                Text("Rules are evaluated top to bottom. The first rule matching the model decides which thinking parameters are sent.")
                if let hit = resolvedHitDescription() {
                    PsycheLabel(hit, icon: .scope, iconSize: 14)
                        .font(PsycheTypography.bodySmall)
                        .foregroundStyle(PsycheColors.textAccent)
                }
                Text("Default rules are built in and cannot be deleted. Add a rule above them to override one.")
                    .foregroundStyle(PsycheColors.textSecondary)
            }
            .font(PsycheTypography.bodySmall)
        }
        .task(id: instanceId) {
            guard !didLoad else { return }
            didLoad = true
            await reload()
        }
        .onChange(of: editorRequest?.id) { _ in
            if editorRequest == nil { Task { await reload() } }
        }
    }

    // MARK: - Rows

    @ViewBuilder
    private func ruleRow(_ rule: ThinkingRule, isBuiltIn: Bool) -> some View {
        HStack(spacing: PsycheSpacing.smPlus) {
            VStack(alignment: .leading, spacing: PsycheSpacing.xxs) {
                HStack(spacing: PsycheSpacing.xsPlus) {
                    Text(rule.label)
                        .font(isBuiltIn ? PsycheTypography.bodyMedium : PsycheTypography.bodyLarge)
                        .foregroundStyle(PsycheColors.textPrimary)
                    if isBuiltIn {
                        PsycheIconView(systemName: "lock.fill")
                            .font(PsycheTypography.labelSmall)
                            .foregroundStyle(PsycheColors.iconTertiary)
                            .accessibilityHidden(true)
                    }
                }
                Text(rule.scope.displayText)
                    .font(PsycheTypography.bodySmall)
                    .foregroundStyle(PsycheColors.textSecondary)
                if let fmt = rule.wireFormat {
                    Text(fmt.displaySummary)
                        .font(PsycheTypography.labelSmall)
                        .foregroundStyle(PsycheColors.textTertiary)
                }
            }
            Spacer()
            PsycheIconView(systemName: "chevron.right")
                .font(.system(size: PsycheMetrics.Settings.disclosureSize, weight: .semibold))
                .foregroundStyle(PsycheColors.iconDisclosure)
                .accessibilityHidden(true)
        }
        .contentShape(Rectangle())
    }

    // MARK: - Actions

    private func deleteUserRules(at offsets: IndexSet) {
        let ids = offsets.map { userRules[$0].id }
        Task {
            for id in ids {
                await ProviderConfigStore.shared.deleteThinkingRule(id: id, instanceId: instanceId)
            }
            await reload()
        }
    }

    private func moveUserRules(from source: IndexSet, to destination: Int) {
        var reordered = userRules
        reordered.move(fromOffsets: source, toOffset: destination)
        userRules = reordered
        let ids = reordered.map(\.id)
        Task {
            await ProviderConfigStore.shared.reorderThinkingRules(instanceId: instanceId, orderedIds: ids)
            await reload()
        }
    }

    private func reload() async {
        userRules = await ProviderConfigStore.shared.thinkingRules(for: instanceId)
        builtInRules = ThinkingRuleResolver.builtInRulesForDisplay(instanceId: instanceId)
    }

    /// Which rule currently wins for `sampleModelId` - design §8.2's minimum viable trace.
    private func resolvedHitDescription() -> String? {
        guard let model = sampleModelId else { return nil }
        let all = userRules + builtInRules
        guard let idx = all.firstIndex(where: { $0.scope.matches(model) }) else { return nil }
        let rule = all[idx]
        return AppLocalized("\(model) → rule #\(idx + 1) “\(rule.label)”")
    }
}

/// What the provider detail screen should present in the rule editor sheet.
struct ThinkingRuleEditorRequest: Identifiable, Equatable {
    /// The rule to seed the editor with. nil = a blank new rule.
    let rule: ThinkingRule?
    /// True when saving should create a NEW rule rather than update `rule` in place.
    let isNew: Bool

    var id: String { (rule?.id ?? "new") + (isNew ? ":new" : ":edit") }
}
