import SwiftUI
import UniformTypeIdentifiers

/// Lists all configured provider instances grouped by provider type.
/// Replaces the old ProvidersView for the new multi-instance model.
struct ProviderInstancesView: View {
    @ObservedObject private var store = ProviderConfigStore.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showAddProvider = false
    @State private var showImportFile = false
    @State private var importMessage: String?
    @State private var showImportResult = false
    @State private var forceSyncToast: String?
    @AppStorage("cloudSync.v2.enabled") private var iCloudSyncEnabled: Bool = false
    /// [T-provider-group-swipe-actions] Swipe-to-edit target. Value-driven so
    /// the swipe opens the SAME detail screen the row's NavigationLink does,
    /// rather than a second editor that could drift from it.
    @State private var editingInstanceId: String?
    /// Swipe-to-delete target. Deletion goes through the existing confirmation
    /// alert — a provider carries API keys and every model entry under it, so
    /// it must never be a one-swipe irreversible act.
    @State private var pendingDeleteInstance: ProviderInstance?

    var body: some View {
        List {
            // [T-mimo-shadow-voice] EVERY instance appears under its providerType
            // section now (no voice-only exclusion) — a mixed vendor like MiMo
            // shows its text models here AND a shadow voice row below ("dual
            // visibility"). Pure-voice vendors (ElevenLabs etc.) still appear here
            // too; they just have no usable text models, which is expected.
            let byType = Dictionary(grouping: store.instances, by: \.providerType)
            ForEach(ProviderType.allCases, id: \.self) { type in
                if let instancesOfType = byType[type] {
                    Section {
                        ForEach(instancesOfType) { instance in
                            NavigationLink {
                                ProviderInstanceDetailView(instanceId: instance.id)
                            } label: {
                                InstanceRow(instance: instance)
                            }
                            .settingsNovaListCardRow()
                            // [T-provider-group-swipe-actions] Swipe actions and
                            // `.onMove` coexist without extra work: UIKit routes a
                            // horizontal drag to the row's swipe actions and a
                            // vertical one to the reorder engine, and in edit mode
                            // the drag handles take over entirely. No custom
                            // gesture is introduced here precisely so that
                            // arbitration stays UIKit's.
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                // Destructive first = rightmost, the platform's
                                // position for Delete. `allowsFullSwipe: false`
                                // so a long swipe cannot delete a provider (and
                                // its keys) without the confirmation below.
                                Button(role: .destructive) {
                                    pendingDeleteInstance = instance
                                } label: {
                                    PsycheLabel("Delete", icon: .trash)
                                }
                                Button {
                                    editingInstanceId = instance.id
                                } label: {
                                    PsycheLabel("Edit", icon: .pencilLine)
                                }
                                .tint(PsycheColors.textAccent)
                            }
                        }
                        .onMove { source, destination in
                            moveInstances(in: type, from: source, to: destination)
                        }
                    } header: {
                        Text(type.displayName)
                            .psycheSectionHeaderText()
                    }
                    .listSectionSeparator(.hidden)
                }
            }
            // [T-mimo-shadow-voice] Voice Services = a read-only SHADOW view of any
            // instance that has audio-modality models, FOLDED by base URL so two
            // instances on the same host show one row (shares that instance's
            // credential/endpoint). Tapping opens the shadow detail (voice models
            // + a "disable this voice row" toggle).
            let shadows = store.shadowVoiceProviders()
            if !shadows.isEmpty {
                Section {
                    if store.hasFoldedShadowDuplicates() {
                        // Non-destructive hint: same MiMo service configured twice.
                        HStack(alignment: .top, spacing: PsycheSpacing.sm) {
                            PsycheIconView(systemName: "info.circle")
                                .foregroundStyle(PsycheColors.iconSecondary)
                                .accessibilityHidden(true)
                            Text("A voice service is configured more than once. Voice is merged into a single row here; you can delete the extra provider above if you want.",
                                 comment: "Duplicate voice provider hint")
                                .font(PsycheTypography.bodySmall)
                                .foregroundStyle(PsycheColors.textSecondary)
                        }
                        .settingsNovaListCardRow()
                    }
                    ForEach(shadows) { shadow in
                        NavigationLink {
                            ShadowVoiceProviderDetailView(instanceId: shadow.instanceId)
                        } label: {
                            ShadowVoiceRow(shadow: shadow)
                        }
                        .settingsNovaListCardRow()
                    }
                } header: {
                    Text("Voice Services")
                        .psycheSectionHeaderText()
                }
                .listSectionSeparator(.hidden)
            }

            if store.instances.isEmpty {
                Section {
                    PsycheEmptyStateCard(
                        systemImage: "key.slash",
                        title: "No providers configured",
                        subtitle: "Add a provider to get started."
                    ) {
                        Button {
                            showAddProvider = true
                        } label: {
                            PsycheLabel(AppLocalized("Add Provider"), icon: .plus)
                                .font(PsycheTypography.labelLarge)
                        }
                        .buttonStyle(PsychePrimaryCapsuleButtonStyle())
                    }
                    .settingsNovaListCardRow()
                }
                .listSectionSeparator(.hidden)
            }
        }
        .psycheSettingsFlatListCanvas()
        .navigationTitle("Providers")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !store.instances.isEmpty {
                ToolbarItem(placement: .topBarLeading) {
                    EditButton()
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button {
                        showAddProvider = true
                    } label: {
                        PsycheLabel(AppLocalized("Add Provider"), icon: .plus)
                    }
                    Button {
                        showImportFile = true
                    } label: {
                        PsycheLabel(AppLocalized("Import Provider"), icon: .download)
                    }
                    if #available(iOS 17.0, *), iCloudSyncEnabled {
                        Divider()
                        Button {
                            Task { await forceSyncProviders() }
                        } label: {
                            PsycheLabel(AppLocalized("Force iCloud Sync"), icon: .cloudSync)
                        }
                    }
                } label: {
                    PsycheIconView(.plus, size: PsycheIconMetrics.action)
                }
                .accessibilityLabel(AppLocalized("Add Provider"))
            }
        }
        .sheet(isPresented: $showAddProvider) {
            NavigationStack {
                AddProviderView()
            }
        }
        .fileImporter(isPresented: $showImportFile, allowedContentTypes: [.json]) { result in
            switch result {
            case .success(let url):
                guard url.startAccessingSecurityScopedResource() else {
                    importMessage = AppLocalized("Cannot access the selected file.")
                    showImportResult = true
                    return
                }
                defer { url.stopAccessingSecurityScopedResource() }
                guard let data = try? Data(contentsOf: url),
                      let json = String(data: data, encoding: .utf8) else {
                    importMessage = AppLocalized("Failed to read file.")
                    showImportResult = true
                    return
                }
                if let label = store.importInstanceJSON(json) {
                    importMessage = AppLocalized("Imported provider \"\(label)\" successfully.")
                } else {
                    importMessage = AppLocalized("Invalid provider configuration file.")
                }
                showImportResult = true
            case .failure:
                break
            }
        }
        // [T-provider-group-swipe-actions] Swipe-Edit lands on the very screen
        // the row taps into, so there is one provider editor, not two.
        //
        // [T-swipe-edit-white-screen] The destination is built from the id
        // captured at push time, NOT re-read from `editingInstanceId` inside
        // the closure. The previous form guarded the destination with
        // `if let id = editingInstanceId, store.instances.contains(id)`, which
        // yielded NO content whenever that read came back empty during the
        // swipe's retraction — pushing an opaque blank screen the user was
        // stuck on. See SwipeEditDestination.swift for the full mechanism.
        //
        // The deleted-while-open case that guard was aiming at is handled by
        // ProviderInstanceDetailView itself, which is reached the same way by
        // the row tap and so must already tolerate a vanishing instance.
        .swipeEditDestination(item: $editingInstanceId) { id in
            ProviderInstanceDetailView(instanceId: id)
        }
        // Same wording and same call (`store.removeInstance`) as the Delete
        // button inside ProviderInstanceDetailView — the swipe is a shortcut to
        // the existing flow, not a second deletion path with its own semantics.
        .alert(
            AppLocalized("Delete Provider"),
            isPresented: Binding(
                get: { pendingDeleteInstance != nil },
                set: { if !$0 { pendingDeleteInstance = nil } }
            ),
            presenting: pendingDeleteInstance
        ) { instance in
            Button("Delete", role: .destructive) {
                store.removeInstance(instance.id)
                pendingDeleteInstance = nil
            }
            Button("Cancel", role: .cancel) { pendingDeleteInstance = nil }
        } message: { _ in
            Text("This will remove the provider and all its model entries. API keys will be deleted from the Keychain.")
        }
        .alert(AppLocalized("Import"), isPresented: $showImportResult) {
            Button("OK") {}
        } message: {
            if let msg = importMessage { Text(msg) }
        }
        .overlay(alignment: .top) {
            if let msg = forceSyncToast {
                Text(msg)
                    .font(PsycheTypography.labelLarge)
                    .foregroundStyle(PsycheColors.interactivePrimaryLabel)
                    .padding(.horizontal, PsycheSpacing.lg)
                    .padding(.vertical, PsycheSpacing.smPlus)
                    .background(PsycheColors.interactivePrimaryBg, in: Capsule())
                    .overlay {
                        Capsule()
                            .strokeBorder(PsycheColors.borderLight, lineWidth: PsycheSpacing.px)
                            .allowsHitTesting(false)
                    }
                    .shadow(color: .black.opacity(0.12), radius: 8, y: 4)
                    .padding(.top, PsycheSpacing.sm)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(PsycheMotion.resolved(PsycheMotion.house, reduceMotion: reduceMotion), value: forceSyncToast)
    }

    @available(iOS 17.0, *)
    private func forceSyncProviders() async {
        // [T-provider-forcesync-v3] markProvidersDirty now re-marks every v3
        // instance/entry/group/rule row (not just the v2 whole-file record that
        // v3 peers drop) and resets the pull-side full-history anchors.
        _ = await ForceSyncHelper.markProvidersDirty()
        await ForceSyncHelper.bidirectionalSync(recordTypes: [
            "ProviderConfig", "ProviderConfigV2",
            "ProviderInstanceV3", "ProviderModelEntryV3",
            "ProviderThinkingRuleV3",
            "SubAgentV3",
        ])
        forceSyncToast = AppLocalized("Syncing providers via iCloud")
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
            forceSyncToast = nil
        }
    }

    // Section .onMove hands us section-relative indices. Map them back onto the
    // global store.instances order so the new order persists to disk and flows
    // through to SessionModelPicker.
    private func moveInstances(in type: ProviderType, from source: IndexSet, to destination: Int) {
        let all = store.instances
        // [T-ios-provider-reorder] The section's ForEach renders llmInstances
        // (voice-only providers filtered OUT into their own section), so the
        // section-relative indices from onMove address THAT list. The filter
        // here must match exactly — including voice-only instances of the same
        // providerType shifted every index and made drops land on the wrong
        // element (item jumps elsewhere / bounces back).
        // [T-mimo-shadow-voice] All instances of this type are section members
        // now (voice-only exclusion removed) — the section renders the full list.
        let isSectionMember: (ProviderInstance) -> Bool = {
            $0.providerType == type
        }
        let sectionIds = all.filter(isSectionMember).map(\.id)
        var reorderedSectionIds = sectionIds
        reorderedSectionIds.move(fromOffsets: source, toOffset: destination)

        // Rebuild global order: walk `all`, and whenever we hit a member of
        // this section, emit the next id from the reordered section list.
        var sectionIter = reorderedSectionIds.makeIterator()
        let newGlobalIds: [String] = all.map { inst in
            isSectionMember(inst) ? (sectionIter.next() ?? inst.id) : inst.id
        }
        store.reorderInstances(newGlobalIds)
    }
}

// MARK: - Instance Row

/// [T-ios-provider-row-keychain-in-body] Per-row credential display state, resolved
/// ONCE per (instance, authRevision) instead of on every SwiftUI body evaluation.
///
/// `isConfigured` and `credentialSummary` were each reading Keychain directly from
/// `body`. Every `SecItemCopyMatching` is a synchronous XPC round-trip to
/// `securityd`, so one body pass over N provider rows cost 2N blocking IPCs on the
/// MAIN THREAD — a real user log shows 110 `caller=isConfigured` +
/// 110 `caller=credentialSummary` reads in a single session (655 Keychain reads
/// overall). A crash report from that same session caught the main thread parked
/// inside `SecItemCopyMatching` under `InstanceRow.body`.
///
/// This is the same hazard `ProviderCredentialCache`
/// ([T-new-session-hang-credential-cache]) already exists for; the row simply
/// bypassed it. A separate cache is used rather than `hasAnyCredential` because
/// the row needs strictly more than a Bool — it renders the MASKED KEY, and its
/// OAuth notion of "authenticated" is per-provider-manager, not the router's
/// any-credential test. Reusing `hasAnyCredential` here would silently change
/// what the row displays.
///
/// Keying on `authRevision` (bumped by `notifyAuthChanged` on every credential
/// write/delete) makes invalidation exact: the UI still updates immediately after
/// the user adds or removes a key. The TTL is only a backstop for credential
/// changes that happen outside the app (Keychain iCloud sync).
final class ProviderRowCredentialCache: @unchecked Sendable {
    static let shared = ProviderRowCredentialCache()

    struct Display {
        let isConfigured: Bool
        let summary: String
        /// [T-oauth-keep-credentials] OAuth credential kept but its refresh was
        /// rejected — row renders red until the user signs in again.
        var needsReauth = false
    }

    /// Backstop only — `authRevision` is the primary invalidation signal.
    private static let ttl: TimeInterval = 15

    private let lock = NSLock()
    private var entries: [String: (value: Display, revision: UInt, at: Date)] = [:]

    private init() {}

    /// Drop everything. Called from the SAME places that clear
    /// `ProviderCredentialCache`, because those events (Keychain iCloud
    /// `view-change`, app foreground) change credentials WITHOUT bumping
    /// `authRevision` — so the revision key alone would not notice them.
    func invalidateAll() {
        lock.lock()
        entries.removeAll()
        lock.unlock()
    }

    func value(for instanceId: String, revision: UInt, probe: () -> Display) -> Display {
        let now = Date()
        lock.lock()
        if let e = entries[instanceId], e.revision == revision,
           now.timeIntervalSince(e.at) < Self.ttl {
            lock.unlock()
            return e.value
        }
        lock.unlock()

        // Probe runs OUTSIDE the lock — it does Keychain XPC and must not
        // serialize concurrent probes for different instances.
        let fresh = probe()

        lock.lock()
        entries[instanceId] = (fresh, revision, now)
        lock.unlock()
        return fresh
    }
}

private struct InstanceRow: View {
    let instance: ProviderInstance
    @ObservedObject private var store = ProviderConfigStore.shared

    /// Both display properties come from one cached probe, so a body pass costs
    /// zero Keychain round-trips once warm.
    private var credentialDisplay: ProviderRowCredentialCache.Display {
        ProviderRowCredentialCache.shared.value(for: instance.id, revision: store.authRevision) {
            let configured: Bool
            let summary: String
            var needsReauth = false
            switch instance.credentialType {
            case .apiKey:
                // Single Keychain read serves BOTH the dot and the masked subtitle;
                // previously these were two independent reads of the same item.
                let key = ProviderKeychainHelper.loadAPIKey(instanceId: instance.id)
                // [T-empty-key-compat-endpoints] A keyless third-party
                // compatible endpoint is configured-by-definition; say so
                // instead of the alarming "No API key".
                if key == nil, instance.allowsEmptyAPIKey {
                    configured = true
                    summary = AppLocalized("No key required")
                } else {
                    configured = key != nil
                    summary = key.map(Self.maskKey) ?? AppLocalized("No API key")
                }
            case .oauth:
                let authed = Self.probeOAuthAuthenticated(instance)
                needsReauth = authed && ProviderKeychainHelper.oauthNeedsReauth(instanceId: instance.id)
                configured = authed && !needsReauth
                summary = needsReauth ? AppLocalized("Sign-in expired")
                    : authed ? AppLocalized("Authenticated")
                    : AppLocalized("Not authenticated")
            }
            return .init(isConfigured: configured, summary: summary, needsReauth: needsReauth)
        }
    }

    private var isConfigured: Bool { credentialDisplay.isConfigured }

    private var credentialSummary: String { credentialDisplay.summary }

    /// The uncached OAuth probe. `static` so the cache closure can call it without
    /// capturing `self` (the row is a short-lived struct; the cache outlives it).
    private static func probeOAuthAuthenticated(_ instance: ProviderInstance) -> Bool {
        // Manual OAuth token is always considered authenticated
        if ProviderKeychainHelper.loadOAuthString(instanceId: instance.id, account: "manual-oauth-token") != nil {
            return true
        }
        switch instance.providerType {
        case .anthropic: return ClaudeOAuthManager.shared.isAuthenticated(instanceId: instance.id)
        case .gemini: return GeminiOAuthManager.shared.isAuthenticated(instanceId: instance.id)
        case .openAI: return CodexOAuthManager.shared.isAuthenticated(instanceId: instance.id)
        case .antigravity: return AntigravityOAuthManager.shared.isAuthenticated(instanceId: instance.id)
        case .openRouter: return OpenRouterOAuthManager.shared.isAuthenticated(instanceId: instance.id)
        case .openAIResponses: return false // API key only
        case .xAI: return XAIOAuthManager.shared.isAuthenticated(instanceId: instance.id)
        case .kimiCode: return KimiOAuthManager.shared.isAuthenticated(instanceId: instance.id)
        case .githubCopilot: return CopilotOAuthManager.shared.isAuthenticated(instanceId: instance.id)
        case .unsupported: return false // synced from newer build
        }
    }

    private var modelCount: Int {
        store.visibleEntries(for: instance.id).count
    }

    var body: some View {
        let _ = store.authRevision  // subscribe to OAuth state changes
        let visual = PsycheProviderVisuals.icon(for: instance.providerType)
        HStack(spacing: PsycheSpacing.md) {
            PsycheSettingsIconBadge(systemImage: visual.systemImage, tint: visual.tint)

            VStack(alignment: .leading, spacing: PsycheSpacing.xxs) {
                Text(instance.label)
                    .font(PsycheTypography.titleMedium)
                    .foregroundStyle(PsycheColors.textPrimary)
                    .lineLimit(1)
                HStack(spacing: PsycheSpacing.xsPlus) {
                    Text(instance.credentialType == .apiKey ? "API Key" : "OAuth")
                        .font(PsycheTypography.bodySmall)
                        .foregroundStyle(PsycheColors.textSecondary)
                    Text("·")
                        .font(PsycheTypography.bodySmall)
                        .foregroundStyle(PsycheColors.textTertiary)
                    Text(credentialSummary)
                        .font(PsycheTypography.bodySmall.monospacedDigit())
                        .foregroundStyle(credentialDisplay.needsReauth ? PsycheColors.statusErrorText : PsycheColors.textSecondary)
                        .lineLimit(1)
                }
                if modelCount > 0 {
                    Text(AppLocalized("\(modelCount) models"))
                        .font(PsycheTypography.labelSmall.monospacedDigit())
                        .foregroundStyle(PsycheColors.textTertiary)
                }
            }

            Spacer(minLength: PsycheSpacing.sm)

            statusBadge
        }
        .padding(.vertical, PsycheSpacing.xxs)
    }

    @ViewBuilder
    private var statusBadge: some View {
        if !instance.isEnabled {
            PsycheStatusPill("Disabled", tone: .neutral)
        } else if credentialDisplay.needsReauth {
            PsycheStatusPill(localized: AppLocalized("Sign-in expired"), tone: .error, dotColor: PsycheColors.statusErrorText)
        } else if isConfigured {
            if instance.credentialType == .oauth {
                PsycheStatusPill(localized: "OAuth", tone: .success, dotColor: PsycheColors.connectionReady)
            } else {
                PsycheStatusPill("Active", tone: .success, dotColor: PsycheColors.connectionReady)
            }
        } else {
            Circle()
                .fill(PsycheColors.iconTertiary.opacity(0.45))
                .frame(width: PsycheSpacing.sm, height: PsycheSpacing.sm)
                .accessibilityHidden(true)
        }
    }

    /// `static` (was an instance method) so the credential-cache probe closure can
    /// call it without capturing `self`. Pure function — no behaviour change.
    private static func maskKey(_ key: String) -> String {
        guard key.count > 8 else { return "****" }
        return String(key.prefix(6)) + "..." + String(key.suffix(4))
    }
}

// MARK: - Shadow Voice Row [T-mimo-shadow-voice]

/// A Voice Services row backed by another instance's audio-modality models.
private struct ShadowVoiceRow: View {
    let shadow: ProviderConfigStore.ShadowVoiceProvider

    var body: some View {
        HStack(spacing: PsycheSpacing.md) {
            PsycheSettingsIconBadge(systemImage: "waveform", tint: .purple)
            VStack(alignment: .leading, spacing: PsycheSpacing.xxs) {
                Text(shadow.displayName)
                    .font(PsycheTypography.titleMedium)
                    .foregroundStyle(PsycheColors.textPrimary)
                let asr = shadow.inputModels.count
                let tts = shadow.outputModels.count
                Text(voiceSummary(asr: asr, tts: tts))
                    .font(PsycheTypography.labelSmall.monospacedDigit())
                    .foregroundStyle(PsycheColors.textTertiary)
            }
            Spacer(minLength: PsycheSpacing.sm)
            PsycheStatusPill("Voice", tone: .neutral)
        }
        .padding(.vertical, PsycheSpacing.xxs)
    }

    private func voiceSummary(asr: Int, tts: Int) -> String {
        var parts: [String] = []
        if asr > 0 { parts.append(AppLocalized("\(asr) speech-to-text", comment: "ASR model count")) }
        if tts > 0 { parts.append(AppLocalized("\(tts) text-to-speech", comment: "TTS model count")) }
        return parts.joined(separator: " · ")
    }
}

// MARK: - Shared Provider UI Design System Helpers

extension View {
    func psycheGroupedListCanvas() -> some View {
        self
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(PsycheColors.bgGrouped)
    }

    func psycheGroupedFormCanvas() -> some View {
        self
            .scrollContentBackground(.hidden)
            .background(PsycheColors.bgGrouped)
    }

    func psycheGroupedRow() -> some View {
        self
            .listRowBackground(PsycheColors.bgGroupedSurface)
            .listRowSeparatorTint(PsycheColors.separator)
    }

    func psycheSectionHeaderText() -> some View {
        settingsSectionHeading()
    }
}

struct PsycheStatusPill: View {
    enum Tone {
        case neutral, success, warning, error, accent
    }

    private let titleKey: LocalizedStringKey?
    private let localizedText: String?
    let tone: Tone
    var dotColor: Color? = nil

    init(_ title: LocalizedStringKey, tone: Tone = .neutral, dotColor: Color? = nil) {
        self.titleKey = title
        self.localizedText = nil
        self.tone = tone
        self.dotColor = dotColor
    }

    init(localized: String, tone: Tone = .neutral, dotColor: Color? = nil) {
        self.titleKey = nil
        self.localizedText = localized
        self.tone = tone
        self.dotColor = dotColor
    }

    private var backgroundColor: Color {
        switch tone {
        case .neutral, .accent: return PsycheColors.bgSecondary
        case .success: return PsycheColors.statusSuccessBg
        case .warning: return PsycheColors.statusWarningBg
        case .error: return PsycheColors.statusErrorBg
        }
    }

    private var foregroundColor: Color {
        switch tone {
        case .neutral: return PsycheColors.textSecondary
        case .accent: return PsycheColors.textAccent
        case .success: return PsycheColors.statusSuccessText
        case .warning: return PsycheColors.statusWarningText
        case .error: return PsycheColors.statusErrorText
        }
    }

    var body: some View {
        HStack(spacing: PsycheSpacing.xs) {
            if let dotColor {
                Circle()
                    .fill(dotColor)
                    .frame(width: 6, height: 6)
                    .accessibilityHidden(true)
            }
            if let titleKey {
                Text(titleKey)
                    .lineLimit(1)
            } else if let localizedText {
                Text(localizedText)
                    .lineLimit(1)
            }
        }
        .font(PsycheTypography.labelSmall.weight(.semibold))
        .foregroundStyle(foregroundColor)
        .padding(.horizontal, PsycheSpacing.sm)
        .padding(.vertical, PsycheSpacing.xxs)
        .background(backgroundColor, in: Capsule())
        .fixedSize()
    }
}

enum PsycheProviderVisuals {
    static func icon(for type: ProviderType) -> (systemImage: String, tint: PsycheCategoryTint) {
        switch type {
        case .anthropic: return ("sparkles", .purple)
        case .gemini: return ("diamond", .blue)
        case .openAI: return ("circle.hexagongrid", .green)
        case .antigravity: return ("ant", .orange)
        case .openRouter: return ("arrow.triangle.branch", .blue)
        case .openAIResponses: return ("arrow.trianglehead.2.counterclockwise", .green)
        case .xAI: return ("x.circle", .neutral)
        case .kimiCode: return ("moon.stars", .purple)
        case .githubCopilot: return ("chevron.left.forwardslash.chevron.right", .neutral)
        case .unsupported: return ("questionmark.circle", .neutral)
        }
    }

    static func tint(forProviderName provider: String) -> PsycheCategoryTint {
        switch provider {
        case "Anthropic": return .purple
        case "Google", "Google Gemini": return .blue
        case "OpenAI": return .green
        case "Antigravity": return .orange
        case "OpenRouter": return .blue
        default: return .neutral
        }
    }

    static func tint(forVoiceTemplateId id: String) -> PsycheCategoryTint {
        switch id {
        case "elevenlabs": return .neutral
        case "deepgram": return .green
        case "azure-tts", "doubao": return .blue
        case "minimax": return .red
        case "alibaba", "mimo": return .orange
        case "xunfei": return .purple
        default: return .neutral
        }
    }

    static func modalityBadges(for model: LLMModel) -> [String] {
        let m = model.capabilities.supportedModalities
        var badges: [String] = []
        if m.contains(.imageInput)  { badges.append("img") }
        if m.contains(.audioInput)  { badges.append("audio") }
        if m.contains(.videoInput)  { badges.append("video") }
        if m.contains(.pdfInput)    { badges.append("pdf") }
        if m.contains(.imageOutput) { badges.append("img-out") }
        if m.contains(.audioOutput) { badges.append("audio-out") }
        if m.contains(.videoOutput) { badges.append("video-out") }
        return badges
    }
}

struct PsycheModalityCapsule: View {
    let text: String

    var body: some View {
        Text(text)
            .font(PsycheTypography.labelSmall.weight(.medium))
            .foregroundStyle(PsycheColors.textSecondary)
            .padding(.horizontal, PsycheSpacing.xsPlus)
            .padding(.vertical, 1)
            .background(PsycheColors.bgSecondary, in: Capsule())
            .fixedSize()
    }
}

struct PsycheEmptyStateCard<Action: View>: View {
    let systemImage: String
    let title: LocalizedStringKey
    let subtitle: LocalizedStringKey
    @ViewBuilder let action: () -> Action

    init(
        systemImage: String,
        title: LocalizedStringKey,
        subtitle: LocalizedStringKey,
        @ViewBuilder action: @escaping () -> Action = { EmptyView() }
    ) {
        self.systemImage = systemImage
        self.title = title
        self.subtitle = subtitle
        self.action = action
    }

    var body: some View {
        VStack(spacing: PsycheSpacing.md) {
            PsycheIconView(systemName: systemImage, size: 30)
                .foregroundStyle(PsycheColors.iconTertiary)
                .frame(width: PsycheSpacing.s56, height: PsycheSpacing.s56)
                .background(PsycheColors.bgListIcon, in: RoundedRectangle(cornerRadius: PsycheRadius.surface, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: PsycheRadius.surface, style: .continuous)
                        .strokeBorder(PsycheColors.borderListIcon, lineWidth: PsycheSpacing.px)
                        .allowsHitTesting(false)
                }
                .accessibilityHidden(true)

            VStack(spacing: PsycheSpacing.xs) {
                Text(title)
                    .font(PsycheTypography.titleSmall)
                    .foregroundStyle(PsycheColors.textSecondary)
                Text(subtitle)
                    .font(PsycheTypography.bodySmall)
                    .foregroundStyle(PsycheColors.textTertiary)
                    .multilineTextAlignment(.center)
            }

            action()
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, PsycheSpacing.xl)
    }
}
