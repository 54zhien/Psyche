//
//  AppLocalization.swift
//  Psyche
//

import Foundation

/// The bundle localized lookups should read from.
enum AppBundle {
    /// First-launch language.
    static let defaultLanguageCode = "zh-Hans"

    static var current: Bundle {
        Bundle.main.languageBundle ?? Bundle.main
    }
}

/// Localized string that follows the in-app language override.
@_disfavoredOverload
func AppLocalized(_ key: String.LocalizationValue, comment: StaticString? = nil) -> String {
    String(localized: key, bundle: AppBundle.current, comment: comment)
}

/// Plain-literal keys - the vast majority of call sites - resolve here and are memoized per bundle.
func AppLocalized(_ key: StaticString, comment: StaticString? = nil) -> String {
    let bundle = AppBundle.current
    let plain = key.description
    if let hit = LocalizedStringCache.lookup(plain, bundle: bundle) { return hit }
    let value = String(localized: String.LocalizationValue(plain), bundle: bundle, comment: comment)
    LocalizedStringCache.store(value, for: plain, bundle: bundle)
    return value
}

/// Process-wide memo for `AppLocalized`, keyed by the localization key and scoped to the bundle it was
/// resolved from, so an in-app language switch (a different `.lproj` bundle) starts a fresh table.
enum LocalizedStringCache {
    private static let lock = NSLock()
    private static var table: [String: String] = [:]
    private static var tableBundle: ObjectIdentifier?
    /// Bounds memory if a caller ever feeds unbounded distinct keys.
    static let capacity = 4096

    static func lookup(_ key: String, bundle: Bundle) -> String? {
        lock.lock(); defer { lock.unlock() }
        guard tableBundle == ObjectIdentifier(bundle) else { return nil }
        return table[key]
    }

    static func store(_ value: String, for key: String, bundle: Bundle) {
        lock.lock(); defer { lock.unlock() }
        let id = ObjectIdentifier(bundle)
        if tableBundle != id || table.count >= capacity {
            table.removeAll(keepingCapacity: true)
            tableBundle = id
        }
        table[key] = value
    }
}

/// `LocalizedStringResource` overload, for call sites that already hold a resource (App Intents build
/// these) rather than a literal key.
func AppLocalized(resource: LocalizedStringResource) -> String {
    String(localized: resource)
}
