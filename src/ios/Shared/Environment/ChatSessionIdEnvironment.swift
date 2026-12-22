//
//  ChatSessionIdEnvironment.swift
//  Psyche
//

import SwiftUI

private struct ChatSessionIdKey: EnvironmentKey {
    static let defaultValue: String? = nil
}

extension EnvironmentValues {
    var chatSessionId: String? {
        get { self[ChatSessionIdKey.self] }
        set { self[ChatSessionIdKey.self] = newValue }
    }
}
