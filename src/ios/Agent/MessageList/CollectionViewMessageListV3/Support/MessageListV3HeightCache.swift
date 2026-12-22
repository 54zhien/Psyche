//
//  MessageListV3HeightCache.swift
//  Psyche
//

import SwiftUI
import UIKit
import Combine
import UniformTypeIdentifiers

// MARK: - Height cache [T-ios-listsessions-perf]

/// Cache key for a measured text-block height.
struct HeightCacheKey: Hashable {
    let contentLength: Int
    let contentHash: Int
    let width: Int
    let fontSize: Int

    init(content: String, width: CGFloat, fontSize: CGFloat) {
        self.contentLength = content.count
        self.contentHash = content.hashValue
        self.width = Int((width * 100).rounded())
        self.fontSize = Int((fontSize * 100).rounded())
    }
}

/// Small insertion-ordered LRU for measured heights.
struct HeightLRU {
    private var storage: [HeightCacheKey: CGFloat] = [:]
    /// Keys oldest-first.
    private var order: [HeightCacheKey] = []
    private let capacity: Int

    init(capacity: Int) {
        self.capacity = max(1, capacity)
        storage.reserveCapacity(self.capacity)
        order.reserveCapacity(self.capacity)
    }

    var count: Int { storage.count }

    subscript(key: HeightCacheKey) -> CGFloat? {
        get { storage[key] }
        set {
            guard let newValue else {
                if storage.removeValue(forKey: key) != nil {
                    order.removeAll { $0 == key }
                }
                return
            }
            if storage.updateValue(newValue, forKey: key) == nil {
                order.append(key)
                while order.count > capacity {
                    let oldest = order.removeFirst()
                    storage.removeValue(forKey: oldest)
                }
            }
        }
    }

    mutating func removeAll() {
        storage.removeAll(keepingCapacity: true)
        order.removeAll(keepingCapacity: true)
    }
}
