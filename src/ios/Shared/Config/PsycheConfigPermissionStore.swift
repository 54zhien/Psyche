import Foundation
import Combine

/// Master switch controlling whether the agent can use the `psyche-config` CLI at all.
@MainActor
final class PsycheConfigPermissionStore: ObservableObject {
    static let shared = PsycheConfigPermissionStore()

    static let userDefaultsKey = "permissions.psycheConfig.enabled"

    @Published var enabled: Bool {
        didSet {
            UserDefaults.standard.set(enabled, forKey: Self.userDefaultsKey)
        }
    }

    private init() {
        if UserDefaults.standard.object(forKey: Self.userDefaultsKey) == nil {
            self.enabled = true
        } else {
            self.enabled = UserDefaults.standard.bool(forKey: Self.userDefaultsKey)
        }
    }
}
