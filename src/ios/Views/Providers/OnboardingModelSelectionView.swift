import SwiftUI

/// Onboarding step 2: pick one or more models from all configured providers and create a "Default
/// Models" group.
struct OnboardingModelSelectionView: View {
    @ObservedObject private var store = ProviderConfigStore.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    @State private var selectedModelEntryIds: [String] = []
    @State private var searchText: String = ""

    @State private var isFetching = false
    @State private var fetchError: String?
    /// Which instance the manual-add sheet targets.
    @State private var manualAddTarget: ManualAddTarget?

    private struct ManualAddTarget: Identifiable {
        let instanceId: String
        var id: String { instanceId }
    }

    /// All visible model entries across all enabled instances.
    private var allEntries: [ModelEntry] {
        store.instances
            .filter(\.isEnabled)
            .flatMap { store.visibleEntries(for: $0.id) }
    }

    var body: some View {
        List {
            if allEntries.isEmpty {
                if let fetchError, !isFetching {
                    Section {
                        VStack(alignment: .leading, spacing: PsycheSpacing.md) {
                            HStack(alignment: .top, spacing: PsycheSpacing.sm) {
                                PsycheIconView(systemName: "exclamationmark.triangle")
                                    .font(PsycheTypography.titleSmall)
                                    .foregroundStyle(PsycheColors.statusWarningText)
                                    .accessibilityHidden(true)
                                Text("Could not fetch the model list automatically.")
                                    .font(PsycheTypography.bodyMedium)
                                    .foregroundStyle(PsycheColors.textPrimary)
                            }
                            if fetchError != AppLocalized("Could not fetch the model list automatically.") {
                                Text(fetchError)
                                    .font(PsycheTypography.bodySmall)
                                    .foregroundStyle(PsycheColors.textSecondary)
                            }
                            HStack(spacing: PsycheSpacing.md) {
                                Button {
                                    fetchMissingModels()
                                } label: {
                                    PsycheLabel("Retry", icon: .refresh, iconSize: 14)
                                        .font(PsycheTypography.labelLarge)
                                        .foregroundStyle(PsycheColors.textPrimary)
                                        .padding(.horizontal, PsycheSpacing.md)
                                        .frame(minHeight: PsycheControlHeight.compact)
                                        .background(PsycheColors.interactiveSecondaryBg, in: Capsule())
                                        .overlay {
                                            Capsule()
                                                .strokeBorder(PsycheColors.borderLight, lineWidth: PsycheSpacing.px)
                                                .allowsHitTesting(false)
                                        }
                                }
                                .buttonStyle(.borderless)
                                manualAddButton
                            }
                        }
                        .padding(.vertical, PsycheSpacing.xs)
                        .psycheGroupedRow()
                    } header: {
                        Text("Models")
                            .psycheSectionHeaderText()
                    }
                } else {
                    Section {
                        VStack(alignment: .leading, spacing: PsycheSpacing.md) {
                            PsycheShimmeringText("Loading models...")
                                .font(PsycheTypography.bodyMedium)
                            VStack(alignment: .leading, spacing: PsycheSpacing.sm) {
                                PsycheSkeletonView(height: PsycheSpacing.lg, cornerRadius: PsycheRadius.sm)
                                PsycheSkeletonView(width: 210, height: PsycheSpacing.lg, cornerRadius: PsycheRadius.sm)
                                PsycheSkeletonView(width: 160, height: PsycheSpacing.lg, cornerRadius: PsycheRadius.sm)
                            }
                        }
                        .padding(.vertical, PsycheSpacing.xs)
                        .psycheGroupedRow()
                    } header: {
                        Text("Models")
                            .psycheSectionHeaderText()
                    } footer: {
                        Text("Fetching model list from your provider…")
                            .font(PsycheTypography.bodySmall)
                            .foregroundStyle(PsycheColors.textTertiary)
                    }
                }
            } else {
                let instanceIds = store.instances.filter(\.isEnabled).map(\.id)
                ForEach(instanceIds, id: \.self) { instanceId in
                    let entries = store.visibleEntries(for: instanceId).filter { entry in
                        searchText.isEmpty || entry.model.displayName.localizedCaseInsensitiveContains(searchText)
                    }
                    if !entries.isEmpty, let instance = store.instance(for: instanceId) {
                        Section {
                            ForEach(entries) { entry in
                                modelRow(entry: entry)
                                    .psycheGroupedRow()
                            }
                        } header: {
                            Text(instance.label)
                                .psycheSectionHeaderText()
                        }
                    }
                }
            }
        }
        .psycheGroupedListCanvas()
        .searchable(text: $searchText, prompt: "Filter models")
        .navigationTitle("Select Models")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button("Skip") { dismiss() }
                    .foregroundStyle(PsycheColors.textSecondary)
            }
        }
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 0) {
                Button {
                    createGroupAndDismiss()
                } label: {
                    Text("Next")
                        .font(PsycheTypography.titleMedium)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(PsychePrimaryCapsuleButtonStyle())
                .disabled(selectedModelEntryIds.isEmpty)
                .padding(.horizontal, PsycheSpacing.lg)
                .padding(.vertical, PsycheSpacing.md)
            }
            .background {
                if reduceTransparency {
                    PsycheColors.bgGroupedSurface
                } else {
                    Rectangle().fill(.bar)
                }
            }
            .overlay(alignment: .top) {
                PsycheColors.separator.frame(height: PsycheSpacing.px)
            }
        }
        .sheet(item: $manualAddTarget) { target in
            AddCustomModelSheet(instanceId: target.instanceId)
        }
        .onAppear { fetchMissingModels() }
    }

    /// One button when a single provider is enabled; a menu of providers when several are, since a custom
    /// model must belong to exactly one instance.
    @ViewBuilder
    private var manualAddButton: some View {
        let targets = store.instances.filter(\.isEnabled)
        if targets.count == 1, let only = targets.first {
            Button {
                manualAddTarget = ManualAddTarget(instanceId: only.id)
            } label: {
                manualAddLabel
            }
            .buttonStyle(.borderless)
        } else if !targets.isEmpty {
            Menu {
                ForEach(targets) { inst in
                    Button(inst.label) { manualAddTarget = ManualAddTarget(instanceId: inst.id) }
                }
            } label: {
                manualAddLabel
            }
        }
    }

    private var manualAddLabel: some View {
        PsycheLabel("Add Model Manually", icon: .plus, iconSize: 14)
            .font(PsycheTypography.labelLarge)
            .foregroundStyle(PsycheColors.textPrimary)
            .padding(.horizontal, PsycheSpacing.md)
            .frame(minHeight: PsycheControlHeight.compact)
            .background(PsycheColors.interactiveSecondaryBg, in: Capsule())
            .overlay {
                Capsule()
                    .strokeBorder(PsycheColors.borderLight, lineWidth: PsycheSpacing.px)
                    .allowsHitTesting(false)
            }
    }

    // MARK: - Fetch

    /// Fetch models for every enabled instance that has none yet, bounded by a page-level timeout so an
    /// upstream that never answers cannot pin the spinner.
    private func fetchMissingModels() {
        guard allEntries.isEmpty, !isFetching else { return }
        let targets = store.instances.filter { $0.isEnabled && store.visibleEntries(for: $0.id).isEmpty }
        guard !targets.isEmpty else {
            fetchError = AppLocalized("Could not fetch the model list automatically.")
            return
        }
        isFetching = true
        fetchError = nil
        Task { @MainActor in
            defer { isFetching = false }
            var errors: [String] = []
            do {
                errors = try await OnboardingModelFetch.withTimeout(seconds: OnboardingModelFetch.timeoutSeconds) {
                    await withTaskGroup(of: String?.self, returning: [String].self) { group in
                        for inst in targets {
                            group.addTask {
                                do {
                                    let result = try await ProviderConfigStore.fetchModelsWithFallback(inst, forceRefresh: true)
                                    await ProviderConfigStore.shared.replaceEntries(for: inst.id, models: result.models)
                                    return nil
                                } catch {
                                    return error.localizedDescription
                                }
                            }
                        }
                        var collected: [String] = []
                        for await e in group { if let e { collected.append(e) } }
                        return collected
                    }
                }
            } catch {
                errors = [error.localizedDescription]
            }
            if allEntries.isEmpty {
                fetchError = errors.first ?? AppLocalized("Could not fetch the model list automatically.")
            }
        }
    }

    @ViewBuilder
    private func modelRow(entry: ModelEntry) -> some View {
        let selectionIndex = selectedModelEntryIds.firstIndex(of: entry.id)
        let isSelected = selectionIndex != nil

        Button {
            if let idx = selectionIndex {
                selectedModelEntryIds.remove(at: idx)
            } else {
                selectedModelEntryIds.append(entry.id)
            }
        } label: {
            HStack(spacing: PsycheSpacing.md) {
                Text(entry.model.displayName)
                    .font(PsycheTypography.bodyLarge)
                    .foregroundStyle(PsycheColors.textPrimary)
                Spacer(minLength: PsycheSpacing.sm)
                ZStack {
                    Circle()
                        .fill(isSelected ? PsycheColors.interactivePrimaryBg : Color.clear)
                        .frame(width: PsycheSpacing.xxl, height: PsycheSpacing.xxl)
                    Circle()
                        .strokeBorder(
                            isSelected ? PsycheColors.interactivePrimaryBg : PsycheColors.borderHeavy,
                            lineWidth: 1.5
                        )
                        .frame(width: PsycheSpacing.xxl, height: PsycheSpacing.xxl)
                    if isSelected {
                        PsycheIconView(systemName: "checkmark")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(PsycheColors.interactivePrimaryLabel)
                    }
                }
                .accessibilityHidden(true)
            }
            .frame(minHeight: PsycheControlHeight.standard)
            .contentShape(Rectangle())
        }
        .buttonStyle(PsychePressableButtonStyle())
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func createGroupAndDismiss() {
        let group = ModelGroup(
            name: "Default Models",
            memberEntryIds: selectedModelEntryIds,
            strategy: .fallback
        )
        store.addGroup(group)
        if store.defaultPrimaryGroupId == nil {
            store.defaultPrimaryGroupId = group.id
        }
        dismiss()
    }
}

// MARK: - Bounded fetch  [T-onboarding-model-fetch-fallback]

/// The timeout race behind the onboarding fetch, kept as a free-standing pure helper so it is testable
/// without the view or the store.
enum OnboardingModelFetch {
    /// Long enough for a slow /v1/models plus the models.dev fallback, short enough that a hung upstream
    /// stops looking like a frozen screen.
    static let timeoutSeconds: TimeInterval = 20

    struct TimeoutError: LocalizedError, Equatable {
        let seconds: TimeInterval
        var errorDescription: String? {
            AppLocalized("Timed out after \(Int(seconds)) seconds.")
        }
    }

    /// Runs `operation`, throwing `TimeoutError` if it has not finished within `seconds`.
    static func withTimeout<T: Sendable>(
        seconds: TimeInterval,
        operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await operation() }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                throw TimeoutError(seconds: seconds)
            }
            let first = try await group.next()!
            group.cancelAll()
            return first
        }
    }
}
