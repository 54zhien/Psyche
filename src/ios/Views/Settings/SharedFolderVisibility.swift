//
//  SharedFolderVisibility.swift
//  Psyche
//

import Foundation

enum SharedFolderVisibility {
    /// The three top-level FileProvider subdirs the implementation expose.
    static let allFolderNames: [String] = ["shared", "skills", "memory"]

    private static let appGroupID = "group.com.imzhien.psyche"
    private static let userDefaultsKeyPrefix = "fileProviderVisible."

    private static var store: UserDefaults {
        UserDefaults(suiteName: appGroupID) ?? .standard
    }

    /// Whether the given folder name (e.g. "shared") is currently visible in Files.
    static func isVisible(_ name: String) -> Bool {
        let key = userDefaultsKeyPrefix + name
        if store.object(forKey: key) == nil {
            return true
        }
        return store.bool(forKey: key)
    }

    /// Update the visibility for a folder name.
    static func setVisible(_ name: String, to visible: Bool) {
        store.set(visible, forKey: userDefaultsKeyPrefix + name)
    }

    /// Names of all currently-visible folders.
    static var visibleFolderNames: Set<String> {
        Set(allFolderNames.filter { isVisible($0) })
    }
}
