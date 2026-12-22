import AppIntents
import Foundation

/// "Save Environment Variable to Psyche" - store text a Shortcut captured (a received SMS, clipboard, a
/// note…) as the global environment variable `PSYCHE_SHORTCUT_OPT_<SUFFIX>`.
struct SaveEnvVarIntent: AppIntent {
    static var title: LocalizedStringResource = "Save Environment Variable to Psyche"
    static var description = IntentDescription("Saves text from Shortcuts, such as a received message, as the environment variable PSYCHE_SHORTCUT_OPT_ followed by the name suffix. Every Psyche session can read it in the shell, saving the same name again updates it, and it can be deleted under Settings → Environment Variables.")
    static var openAppWhenRun = false

    @Parameter(title: "Text",
               description: "The text to store, for example the content of a message. Up to 32 KB.",
               requestValueDialog: "What text should Psyche store?",
               inputConnectionBehavior: .connectToPreviousIntentResult)
    var text: String

    @Parameter(title: "Name Suffix",
               description: "Letters, digits and underscores, for example SMS_CODE. The variable is named PSYCHE_SHORTCUT_OPT_ followed by this suffix.",
               requestValueDialog: "What name suffix should the variable use?")
    var suffix: String

    static var parameterSummary: some ParameterSummary {
        Summary("Save \(\.$text) to Psyche as $PSYCHE_SHORTCUT_OPT_\(\.$suffix)")
    }

    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let text = self.text
        let suffix = self.suffix
        let saved = try await MainActor.run {
            try EnvVarStore.shared.saveFromShortcut(suffix: suffix, text: text)
        }
        let key = saved.key
        let disabled = await MainActor.run {
            EnvVarStore.shared.entries.contains { $0.key == key }
                && !EnvVarStore.isKeyEnabledSync(key)
        }
        if disabled {
            let message = AppLocalized("Updated \(key). It is disabled, so Psyche cannot read it until you enable it in Psyche → Settings → Environment Variables.")
            return .result(value: key, dialog: IntentDialog(stringLiteral: message))
        }
        let message = saved.created
            ? AppLocalized("Saved as \(key).\nTo use it, ask Psyche in any chat to read $\(key).\nTo view, edit or delete it, psyche → Settings → Environment Variables.")
            : AppLocalized("Updated \(key).\nTo use it, ask Psyche in any chat to read $\(key).\nTo view, edit or delete it, psyche → Settings → Environment Variables.")
        return .result(value: key, dialog: IntentDialog(stringLiteral: message))
    }
}
