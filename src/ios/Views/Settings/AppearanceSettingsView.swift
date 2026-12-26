//
//  AppearanceSettingsView.swift
//  Psyche - home screen (session list, navigation, settings entry)
//
//  Settings > General. supportedLanguages is also edited by scripts/register_locale.py.
//

import SwiftUI

enum SettingsAppearance: Int, CaseIterable {
    case system = 0, light, dark

    init(mode: Int) {
        self = Self(rawValue: mode) ?? .system
    }

    var label: LocalizedStringKey {
        switch self {
        case .system: "System"
        case .light: "Light"
        case .dark: "Dark"
        }
    }

    var icon: PsycheIcon {
        switch self {
        case .system: .layers
        case .light: .sun
        case .dark: .moon
        }
    }

    /// UIKit-backed previews also read the window's interface style.
    @MainActor
    static func applyToWindows(_ mode: Int) {
        let style: UIUserInterfaceStyle = mode == 1 ? .light : mode == 2 ? .dark : .unspecified
        guard let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene else { return }
        for window in scene.windows where window.overrideUserInterfaceStyle != style {
            window.overrideUserInterfaceStyle = style
        }
    }
}

struct SettingsAppearancePicker: View {
    @Binding var mode: Int
    @Namespace private var selection
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: 0))
            : AnyLayout(HStackLayout(spacing: 0))
        let track = RoundedRectangle(cornerRadius: 18, style: .continuous)
        layout {
            ForEach(SettingsAppearance.allCases, id: \.rawValue) { option in
                segment(option)
            }
        }
        .padding(4)
        .background(PsycheSettingsGold.recess, in: track)
        .animation(PsycheMotion.resolved(PsycheMotion.house, reduceMotion: reduceMotion), value: mode)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Appearance"))
    }

    private func segment(_ option: SettingsAppearance) -> some View {
        let selected = option == SettingsAppearance(mode: mode)
        let label: LocalizedStringKey = option == .system ? "System Theme" : option.label
        return Button {
            if !selected { mode = option.rawValue }
        } label: {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 5) {
                    PsycheIconView(option.icon, size: 17)
                    Text(label)
                }
                .fixedSize(horizontal: true, vertical: false)
                Text(label).multilineTextAlignment(.center)
            }
            .font(.subheadline.weight(selected ? .semibold : .regular))
            .foregroundStyle(selected ? PsycheColors.glassButtonLabel : HomeGold.secondary)
            .padding(.horizontal, 4)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, minHeight: 44)
            .background {
                if selected {
                    let plate = RoundedRectangle(cornerRadius: 14, style: .continuous)
                    plate.fill(HomeGold.accent)
                        .matchedGeometryEffect(id: "appearance", in: selection)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(option.label))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct LanguageOption: Identifiable {
    let id: String   // language code, "" = system
    let name: String  // native name
    let flag: String
}

// Native names are deliberately NOT localized: a language picker shows each
// option in its own language so a user who cannot read the current UI language
// can still find theirs.
//
// [T-ios-inapp-language-string-localized] zh-Hant was missing even though the
// catalog carries a full Traditional Chinese translation, so those users could
// not select it in-app; es is new. Every id here must have a matching .lproj in
// the bundle — `Bundle.setLanguage(_:)` looks the directory up by this string
// and silently falls back to the system language if it is absent.
private let supportedLanguages: [LanguageOption] = [
    LanguageOption(id: "",       name: "System", flag: ""),
    LanguageOption(id: "en",     name: "English", flag: "🇺🇸"),
    LanguageOption(id: "zh-Hans", name: "简体中文", flag: "🇨🇳"),
    LanguageOption(id: "zh-Hant", name: "繁體中文", flag: "🇭🇰"),
    LanguageOption(id: "ja",     name: "日本語", flag: "🇯🇵"),
    LanguageOption(id: "ko",     name: "한국어", flag: "🇰🇷"),
    LanguageOption(id: "es",     name: "Español", flag: "🇪🇸"),
    LanguageOption(id: "fr",     name: "Français", flag: "🇫🇷"),
    LanguageOption(id: "de",     name: "Deutsch", flag: "🇩🇪"),
    LanguageOption(id: "ru",     name: "Русский", flag: "🇷🇺"),
    LanguageOption(id: "id",     name: "Bahasa Indonesia", flag: "🇮🇩"),
    LanguageOption(id: "ms",    name: "Bahasa Melayu", flag: "🇲🇾"),
    LanguageOption(id: "fil",   name: "Filipino", flag: "🇵🇭"),
    LanguageOption(id: "th",    name: "ไทย", flag: "🇹🇭"),
    LanguageOption(id: "tr",    name: "Türkçe", flag: "🇹🇷"),
    LanguageOption(id: "pl",    name: "Polski", flag: "🇵🇱"),
    LanguageOption(id: "ro",    name: "Română", flag: "🇷🇴"),
    LanguageOption(id: "pt-BR", name: "Português (Brasil)", flag: "🇧🇷"),
    LanguageOption(id: "hr",    name: "Hrvatski", flag: "🇭🇷"),
]

private struct FontScaleRow: View {
    let label: LocalizedStringKey
    @Binding var level: FontScaleLevel
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private static let cases = FontScaleLevel.allCases
    private var currentIndex: Int { Self.cases.firstIndex(of: level) ?? 0 }

    var body: some View {
        let stacked = dynamicTypeSize.isAccessibilitySize
        let layout = stacked
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: PsycheSpacing.xs))
            : AnyLayout(HStackLayout(spacing: PsycheSpacing.sm))
        layout {
            Text(label)
                .font(.system(size: 17 * level.multiplier))
                .foregroundStyle(PsycheColors.textPrimary)
            if !stacked { Spacer(minLength: 0) }
            HStack(spacing: 0) {
                stepButton(-1, icon: .minusCircle, title: "Decrease Font Size")
                Text(Double(level.multiplier), format: .percent.precision(.fractionLength(0)))
                    .monospacedDigit()
                    .frame(minWidth: 50)
                stepButton(1, icon: .plusCircle, title: "Increase Font Size")
            }
            .fixedSize()
            .background(PsycheSettingsGold.recess, in: Capsule())
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(label))
        .accessibilityValue(Text(Double(level.multiplier), format: .percent.precision(.fractionLength(0))))
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: step(1)
            case .decrement: step(-1)
            @unknown default: break
            }
        }
    }

    private func step(_ delta: Int) {
        let index = currentIndex + delta
        guard Self.cases.indices.contains(index) else { return }
        level = Self.cases[index]
    }

    private func stepButton(_ delta: Int, icon: PsycheIcon, title: LocalizedStringKey) -> some View {
        Button {
            step(delta)
        } label: {
            PsycheIconView(icon, size: PsycheIconMetrics.action)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(PsychePressableButtonStyle())
        .opacity(Self.cases.indices.contains(currentIndex + delta) ? 1 : 0.3)
        .disabled(!Self.cases.indices.contains(currentIndex + delta))
        .accessibilityLabel(Text(title))
    }
}

struct AppearanceSettingsView: View {
    @AppStorage(PsycheUIOptions.key) private var intelligentUI = false
    @AppStorage(ChatImageLoader.autoLoadKey) private var autoLoadRemoteImages = false
    @AppStorage("appearanceMode") private var appearanceMode: Int = 0
    @AppStorage("appLanguage") private var appLanguage: String = ""
    /// 0 = Return inserts a newline (default), 1 = Return sends the message.
    @AppStorage("returnKeyBehavior") private var returnKeyBehavior: Int = 0
    /// [T-keyboard-auto-pop default flip] When true, the input field becomes
    /// the first responder ~1.5 s after the model finishes a reply (the
    /// historical behavior). ON by default — most users want the composer
    /// ready for a follow-up immediately. Existing users who explicitly
    /// toggled OFF keep their stored false; users who never opened the
    /// toggle get the new ON default via @AppStorage's fallback.
    @AppStorage("chat.autoFocusAfterReply") private var autoFocusAfterReply: Bool = true
    /// [T-stop-confirm] Ask before the composer's stop button stops a running
    /// task. Read by ChatSendButton through `StopConfirmPolicy.settingsKey`;
    /// [T-stop-mode-longpress] OFF by default, also set from the stop button's long-press.
    @AppStorage(StopConfirmPolicy.settingsKey) private var confirmBeforeStopping: Bool = StopConfirmPolicy.defaultValue
    @ObservedObject private var fontSettings = FontSettings.shared

    var body: some View {
        PsycheSettingsScrollPage {
            themeSection
            fontSection
            chatSections
            PsycheSettingsNovaSection("Advanced") {
                Toggle("Intelligent UI", isOn: $intelligentUI)
                    .settingsSwitchTint()
                    .settingsNovaControlRow()
                    .accessibilityIdentifier("psyche-ui-enabled")
                    .onChange(of: intelligentUI) { _ in
                        NotificationCenter.default.post(name: .psycheUISettingChanged, object: nil)
                    }
            }
        }
        .navigationTitle("General")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var themeSection: some View {
        PsycheSettingsNovaSection("Appearance") {
            SettingsMenuPicker("Theme", value: Text(SettingsAppearance(mode: appearanceMode).label), selection: $appearanceMode) {
                ForEach(SettingsAppearance.allCases, id: \.rawValue) { option in
                    Text(option.label).tag(option.rawValue)
                }
            }

            PsycheSettingsNovaDivider()
            languagePicker
        }
        .onChange(of: appearanceMode) { mode in
            SettingsAppearance.applyToWindows(mode)
        }
    }

    private var languagePicker: some View {
        SettingsMenuPicker(
            "App Language", value: Text(verbatim: languageLabel),
            selection: Binding(get: { appLanguage }, set: changeLanguage)
        ) {
            ForEach(supportedLanguages) { lang in
                if lang.flag.isEmpty {
                    Text("System").tag(lang.id)
                } else {
                    Text("\(lang.flag) \(lang.name)").tag(lang.id)
                }
            }
        }
    }

    private var languageLabel: String {
        guard let language = supportedLanguages.first(where: { $0.id == appLanguage }),
              !language.id.isEmpty else { return AppLocalized("System") }
        return language.name
    }

    private func changeLanguage(_ id: String) {
        guard appLanguage != id else { return }
        // Save the return destination and keep active agents alive across the root language remount.
        UserDefaults.standard.set("appearance", forKey: "pendingSettingsReopen")
        ViewModelCache.shared.suspendAllForTreeRemount()
        appLanguage = id
        Bundle.setLanguage(id.isEmpty ? nil : id)
    }

    private var fontSection: some View {
        PsycheSettingsNovaSection("Font Scale") {
            FontScaleRow(label: "Chat Input", level: $fontSettings.chatInputScale)
                .settingsNovaControlRow()
            PsycheSettingsNovaDivider()
            FontScaleRow(label: "Message Text", level: $fontSettings.messageBaseScale)
                .settingsNovaControlRow()
            PsycheSettingsNovaDivider()
            FontScaleRow(label: "App Base", level: $fontSettings.appBaseScale)
                .settingsNovaControlRow()
            if fontSettings.isModified {
                PsycheSettingsNovaDivider()
                PsycheSettingsNovaActionRow("Reset to Defaults", isDestructive: true) {
                    fontSettings.resetToDefaults()
                }
            }
        }
    }

    private var chatSections: some View {
        PsycheSettingsNovaSection("Messages") {
            SettingsMenuPicker(
                "Return Key", value: returnKeyBehavior == 1 ? Text("Send") : Text("Newline"),
                selection: $returnKeyBehavior
            ) {
                Text("Newline").tag(0)
                Text("Send").tag(1)
            }
            PsycheSettingsNovaDivider()
            Toggle(AppLocalized("Auto-Focus Input After Reply"), isOn: $autoFocusAfterReply)
                .settingsSwitchTint()
                .settingsNovaControlRow()
            PsycheSettingsNovaDivider()
            Toggle(AppLocalized("Automatically load remote images"), isOn: $autoLoadRemoteImages)
                .settingsSwitchTint()
                .settingsNovaControlRow()
            PsycheSettingsNovaDivider()
            Toggle(AppLocalized("Confirm Before Stopping"), isOn: $confirmBeforeStopping)
                .settingsSwitchTint()
                .settingsNovaControlRow()
        }
    }
}

struct SettingsKeepAwakeSection: View {
    /// When true, holds `UIApplication.isIdleTimerDisabled` while any session
    /// is running a task. See `KeepScreenAwakeController`.
    @AppStorage("keepScreenAwakeDuringTasks") private var keepScreenAwakeDuringTasks: Bool = false
    /// [T-always-on-idle-setting] Screen Saver: seconds without a touch before
    /// the black screen, 0 = Off (default). See `AlwaysOnController.idleDelay`.
    @AppStorage(AlwaysOnController.idleSecondsKey) private var alwaysOnIdleSeconds: Int = 0

    /// Settings' choices, plus a value set from `psyche-config` that is not one
    /// of them, so the picker never shows an empty selection.
    private var screenSaverChoices: [Int] {
        let base = AlwaysOnController.idleChoices
        return base.contains(alwaysOnIdleSeconds) ? base : (base + [alwaysOnIdleSeconds]).sorted()
    }

    private static func screenSaverLabel(_ seconds: Int) -> String {
        switch seconds {
        case ..<1: return AppLocalized("Off")
        case 30: return AppLocalized("After 30 Seconds")
        case 60: return AppLocalized("After 1 Minute")
        case 120: return AppLocalized("After 2 Minutes")
        case 300: return AppLocalized("After 5 Minutes")
        default: return String(format: AppLocalized("After %d Seconds"), seconds)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: PsycheSpacing.sm) {
            PsycheSettingsNovaSection("Screen Saver") {
                Toggle(AppLocalized("Keep Screen Awake"), isOn: $keepScreenAwakeDuringTasks)
                    .settingsSwitchTint()
                    .settingsNovaControlRow()
                if keepScreenAwakeDuringTasks {
                    SettingsMenuPicker(
                        "Screen Saver", value: Text(Self.screenSaverLabel(alwaysOnIdleSeconds)),
                        selection: $alwaysOnIdleSeconds
                    ) {
                        ForEach(screenSaverChoices, id: \.self) { seconds in
                            Text(Self.screenSaverLabel(seconds)).tag(seconds)
                        }
                    }
                    .overlay(alignment: .top) {
                        PsycheSettingsNovaDivider()
                    }
                }
            }
            if keepScreenAwakeDuringTasks && alwaysOnIdleSeconds > 0 {
                Text("The screen saver hides the chat until you tap the screen.")
                    .settingsNovaFooter()
            }
        }
    }
}
