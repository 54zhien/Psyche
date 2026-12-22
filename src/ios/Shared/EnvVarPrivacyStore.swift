import Foundation
import SwiftUI

/// Persists the user's "Privacy Mode" preference for shell-execute output.
@MainActor
final class EnvVarPrivacyStore: ObservableObject {
    static let shared = EnvVarPrivacyStore()

    nonisolated static let userDefaultsKey = "envvar.privacy_mode_enabled"
    /// Default ON - secrets stay out of the model's context unless the user explicitly opts out.
    nonisolated static let defaultEnabled = true

    @Published var enabled: Bool {
        didSet {
            UserDefaults.standard.set(enabled, forKey: Self.userDefaultsKey)
        }
    }

    init() {
        let d = UserDefaults.standard
        self.enabled = d.object(forKey: Self.userDefaultsKey) == nil
            ? Self.defaultEnabled
            : d.bool(forKey: Self.userDefaultsKey)
    }

    /// Non-isolated read for use from background threads (e.g. the shell pipeline) without bouncing to the
    /// main actor on every command.
    nonisolated static func isEnabled() -> Bool {
        let d = UserDefaults.standard
        return d.object(forKey: userDefaultsKey) == nil
            ? defaultEnabled
            : d.bool(forKey: userDefaultsKey)
    }
}
