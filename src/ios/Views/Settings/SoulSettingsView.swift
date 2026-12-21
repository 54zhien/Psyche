import SwiftUI

/// Settings page for SOUL.md — Psyche's persistent personality file.
/// Opened by the identity card in Settings.
struct SoulSettingsView: View {
    let botId: String?

    init(botId: String? = BotProfile.defaultMainId) {
        self.botId = botId
    }

    @State private var name: String = SoulMetadata.default.name
    /// [T-soul-custom-icon] The user's identity icon: a Flat Greek avatar
    /// token (`greek:<name>`), an original Grok Bot token
    /// (`grok:<shape>:<color>`), or empty for the default sparkle.
    @State private var icon: String = SoulMetadata.default.icon
    @State private var showIconOptions = false
    @State private var showGreekPicker = false
    @State private var showGrokPicker = false
    @State private var style: String = SoulMetadata.default.style
    @State private var lang: String = SoulMetadata.default.lang
    @State private var bodyText: String = ""
    @State private var saveError: String? = nil
    @State private var didJustSave: Bool = false
    @State private var showRestoreConfirm: Bool = false
    @State private var showForceSyncDone: Bool = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateObject private var loadedRef = LoadedFileRef()
    /// Mirrors `SyncV2Bootstrap.isEnabled` so the Force iCloud Sync row
    /// shows / hides reactively when the user toggles iCloud sync in
    /// Settings. Same pattern as SkillDetailView (#440 / 3a4fe546).
    @AppStorage("cloudSync.v2.enabled") private var iCloudSyncEnabled: Bool = false

    private static var langOptions: [(label: String, value: String)] {
        [
            (AppLocalized("Auto"), "auto"),
            (AppLocalized("Chinese"), "zh"),
            (AppLocalized("English"), "en"),
        ]
    }

    var body: some View {
        PsycheSettingsScrollPage {
            profileHeader

            VStack(spacing: PsycheSpacing.md) {
                TextField("Psyche", text: $name)
                    .textInputAutocapitalization(.words)
                    .submitLabel(.done)
                    .settingsNovaField("Name")
                TextField(AppLocalized("e.g. Warm, direct, opinionated"), text: $style)
                    .settingsNovaField("Style")
            }

            PsycheSettingsNovaSection {
                Menu {
                    Picker("Language", selection: $lang) {
                        ForEach(Self.langOptions, id: \.value) { opt in
                            Text(opt.label).tag(opt.value)
                        }
                    }
                } label: {
                    SettingsNovaPickerLabel(title: "Language", value: Text(verbatim: languageLabel))
                }
                .buttonStyle(PsychePressableButtonStyle())
            }

            VStack(alignment: .leading, spacing: PsycheSpacing.sm) {
                PsycheSettingsNovaSection("Personality Prompt") {
                    personalityEditor
                        .settingsNovaControlRow()
                }
                bodyLengthFooter
                    .settingsNovaFooter()
            }

            PsycheSettingsNovaSection {
                PsycheSettingsNovaActionRow("Restore Default", systemImage: nil, isDestructive: true) {
                    showRestoreConfirm = true
                }

                if #available(iOS 17.0, *), iCloudSyncEnabled {
                    PsycheSettingsNovaDivider()
                    PsycheSettingsNovaActionRow("Force iCloud Sync", systemImage: nil, action: {
                        Task { await forceSyncSoul() }
                    }) {
                        if showForceSyncDone {
                            Text("Queued")
                                .foregroundStyle(PsycheColors.statusSuccessText)
                                .font(PsycheTypography.bodySmall)
                        }
                    }
                }
            }

            if let saveError {
                PsycheSettingsNovaSection {
                    Text(saveError)
                        .font(PsycheTypography.sectionHeader)
                        .foregroundStyle(PsycheColors.statusErrorText)
                        .settingsNovaControlRow()
                }
            }

            SettingsNovaEditorActions(isSaveDisabled: !isDirty || isBodyOverLimit, save: save) {
                dismiss()
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle(AppLocalized("Soul"))
        .navigationBarTitleDisplayMode(.inline)
        .onAppear(perform: reload)
        // Using .alert (not .confirmationDialog) so the dialog stays
        // centered on iPad / Mac. confirmationDialog without a source
        // rect renders as a popover anchored to the screen's top edge
        // on regular-width size classes.
        .alert(
            AppLocalized("Restore Default"),
            isPresented: $showRestoreConfirm
        ) {
            Button(AppLocalized("Restore Default"), role: .destructive, action: restoreDefault)
            Button(AppLocalized("Cancel"), role: .cancel) {}
        } message: {
            Text(AppLocalized("Restore default SOUL.md? Your current personality will be replaced."))
        }
        .modifier(SoulIconEditing(
            icon: $icon,
            showGreekPicker: $showGreekPicker,
            showGrokPicker: $showGrokPicker
        ))
        .overlay(alignment: .bottom) {
            if didJustSave {
                Text(AppLocalized("Saved"))
                    .font(PsycheTypography.titleSmall)
                    .foregroundStyle(PsycheColors.interactivePrimaryLabel)
                    .padding(.horizontal, PsycheSpacing.lg)
                    .padding(.vertical, PsycheSpacing.smPlus)
                    .background(PsycheColors.interactivePrimaryBg, in: Capsule())
                    .padding(.bottom, PsycheSpacing.xxl)
                    .transition(reduceMotion ? .identity : .opacity)
            }
        }
    }

    // MARK: - Subviews

    /// Flat Greek and Grok avatars fill the 72pt header (their artwork
    /// already carries its own margins); the default sparkle renders at 40pt.
    private var profileIconSize: CGFloat {
        if FlatGreekGod.parse(icon: icon) != nil || GrokAvatarIdentity.parse(icon: icon) != nil {
            return 72
        }
        return 40
    }

    private var languageLabel: String {
        Self.langOptions.first { $0.value == lang }?.label ?? lang
    }

    private var profileHeader: some View {
        VStack(spacing: PsycheSpacing.sm) {
            Button {
                showIconOptions = true
            } label: {
                SoulIconView(icon: icon, size: profileIconSize, botId: botId)
                    .frame(width: 72, height: 72)
                    .background(PsycheSettingsHairline.cardFill, in: Circle())
                    .clipShape(Circle())
                    .overlay { Circle().strokeBorder(PsycheSettingsHairline.strokeColor, lineWidth: PsycheSpacing.px) }
                    .contentShape(Circle())
                    .overlay(alignment: .bottomTrailing) {
                        PsycheIconView(.pencil, size: 13)
                            .foregroundStyle(PsycheColors.iconPrimary)
                            .frame(width: 24, height: 24)
                            .background(PsycheSettingsHairline.cardFill, in: Circle())
                            .overlay { Circle().strokeBorder(PsycheSettingsHairline.strokeColor, lineWidth: PsycheSpacing.px) }
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
            }
            .buttonStyle(PsychePressableButtonStyle())
            .accessibilityLabel(AppLocalized("Change icon"))
            // [T-soul-custom-icon] Attached to the BUTTON, not to the whole
            // page. A confirmationDialog anchors its popover to the view it
            // is attached to, so hanging it off the Form (as this first did)
            // pointed the arrow at the middle of the page — visibly at the
            // Style row — instead of at the icon the user tapped.
            .confirmationDialog(AppLocalized("Change icon"), isPresented: $showIconOptions) {
                Button(AppLocalized("Choose Greek Avatar…")) { showGreekPicker = true }
                Button(AppLocalized("Choose Grok Avatar…")) { showGrokPicker = true }
                Button(AppLocalized("Cancel"), role: .cancel) {}
            } message: {
                Text(AppLocalized("Pick an animated Flat Greek avatar or an original Grok Bot avatar. The Greek picker's Default tile restores the default sparkle."))
            }
            Text(verbatim: name.isEmpty ? "Psyche" : name)
                .font(PsycheTypography.titleLarge.weight(.bold))
                .foregroundStyle(PsycheColors.textPrimary)
                .accessibilityAddTraits(.isHeader)
            if !style.trimmingCharacters(in: .whitespaces).isEmpty {
                Text(verbatim: style)
                    .font(PsycheTypography.bodySmall)
                    .foregroundStyle(PsycheColors.textSecondary)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, PsycheSpacing.sm)
        .multilineTextAlignment(.center)
    }

    private var personalityEditor: some View {
        ZStack(alignment: .topLeading) {
            TextEditor(text: $bodyText)
                .frame(minHeight: 220)
                .font(.system(.body, design: .monospaced))
                .scrollContentBackground(.hidden)
                .accessibilityLabel(Text(AppLocalized("Personality Prompt")))
            // SwiftUI's TextEditor has no native placeholder. We render
            // a greyed hint on top when the body is empty + not being
            // typed into. allowsHitTesting(false) so taps fall through
            // to the editor below.
            if bodyText.isEmpty {
                Text(AppLocalized("Describe the personality and voice you want for your agent"))
                    .font(.system(.body, design: .monospaced))
                    .foregroundStyle(.tertiary)
                    .padding(.top, 8)
                    .padding(.leading, 5)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }

    /// Footer under the personality editor. Renders a green count when the
    /// body is within budget and a red over-limit message when it isn't.
    /// Save is disabled in the over-limit branch.
    private var bodyLengthFooter: some View {
        let check = SoulStore.isOverLimit(bodyText)
        return HStack(spacing: 6) {
            if check.isOverLimit {
                PsycheIconView(.warningFilled, size: 16)
                    .foregroundStyle(PsycheColors.statusErrorText)
                    .accessibilityHidden(true)
            }
            switch check {
            case .ok:
                Text(soulBodyCountText(bodyText))
                    .foregroundStyle(.secondary)
            case .overLimit(let count, let cap):
                Text(AppLocalized("Over limit: \(count) / \(cap) tokens. Each CJK character and each Latin word counts as one."))
                    .foregroundStyle(PsycheColors.statusErrorText)
            }
        }
        .font(.footnote)
    }

    /// Counter shown when the body is within budget.
    private func soulBodyCountText(_ body: String) -> String {
        let count = SoulStore.tokenCount(body)
        return AppLocalized("\(count) / \(SoulStore.bodyTokenLimit) tokens")
    }

    private var isBodyOverLimit: Bool {
        SoulStore.isOverLimit(bodyText).isOverLimit
    }

    // MARK: - Persistence

    private var currentFile: SoulFile {
        SoulFile(
            metadata: SoulMetadata(
                name: name.trimmingCharacters(in: .whitespacesAndNewlines),
                style: style,
                lang: lang,
                icon: icon
            ),
            body: bodyText
        )
    }

    private var isDirty: Bool {
        currentFile != loadedRef.value
    }

    private func reload() {
        let file = SoulStore.load(botId: botId) ?? SoulStore.load() ?? SoulFile(metadata: .default, body: "")
        name = file.metadata.name
        icon = file.metadata.icon
        style = file.metadata.style
        lang = file.metadata.lang
        bodyText = file.body
        loadedRef.value = file
        saveError = nil
    }

    private func save() {
        do {
            let f = currentFile
            try SoulStore.save(f, botId: botId)
            if let botId, var bot = BotStore.shared.bot(id: botId) {
                let trimmed = f.metadata.name.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { bot.name = trimmed }
                bot.icon = f.metadata.icon
                Task { @MainActor in
                    await BotStore.shared.updateBot(bot, soulFile: f)
                }
            }
            loadedRef.value = f
            saveError = nil
            withAnimation(PsycheMotion.resolved(PsycheMotion.house, reduceMotion: reduceMotion)) { didJustSave = true }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                withAnimation(PsycheMotion.resolved(PsycheMotion.house, reduceMotion: reduceMotion)) { didJustSave = false }
            }
        } catch {
            saveError = "Save failed: \(error.localizedDescription)"
        }
    }

    /// Bidirectional Soul sync: push local SOUL.md up and pull the
    /// latest remote SoulV2 down. Mirrors `ProviderInstancesView`'s
    /// Force iCloud Sync entry (which uses the same `bidirectionalSync`
    /// helper). iOS-17 gated because the v2 sync surface is.
    @available(iOS 17.0, *)
    @MainActor
    private func forceSyncSoul() async {
        // 1. Re-mark local SOUL.md dirty (if present) so the upload
        //    side ships our copy.
        _ = await ForceSyncHelper.markSoulDirty()
        // 2. Run a full sendNow + fullFetchAndReconcile cycle so any
        //    peer-newer SoulV2 lands and the merger overwrites local
        //    via SoulStore.applyRemoteContent (LWW by mtime).
        await ForceSyncHelper.bidirectionalSync(recordTypes: ["SoulV2"])
        // 3. Re-read the on-disk file in case the merger just replaced
        //    it with a peer's newer copy — otherwise the form stays
        //    showing the pre-sync values.
        reload()
        showForceSyncDone = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { showForceSyncDone = false }
    }

    private func restoreDefault() {
        let parsed = SoulMDParser.parse(SoulStore.defaultContent)
        name = parsed.metadata.name
        style = parsed.metadata.style
        lang = parsed.metadata.lang
        bodyText = parsed.body
        save()
    }

    private final class LoadedFileRef: ObservableObject {
        var value: SoulFile = SoulFile(metadata: .default, body: "")
    }
}

/// [T-soul-custom-icon] The icon picker's presentation chain, lifted out of
/// `SoulSettingsView.body`.
///
/// Not a style choice: inlining these presentation modifiers pushed the
/// `body` expression past what the type-checker will solve ("unable to
/// type-check this expression in reasonable time"). A ViewModifier gives the
/// solver a fresh, small expression to work on.
private struct SoulIconEditing: ViewModifier {
    @Binding var icon: String
    @Binding var showGreekPicker: Bool
    @Binding var showGrokPicker: Bool

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: $showGreekPicker) {
                FlatGreekGodPickerSheet(selectedIcon: icon) { chosen in
                    icon = chosen
                }
            }
            .sheet(isPresented: $showGrokPicker) {
                GrokAvatarPickerSheet(selectedIcon: icon) { chosen in
                    icon = chosen
                }
            }
    }
}
