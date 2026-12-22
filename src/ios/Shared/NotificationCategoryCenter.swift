//
//  NotificationCategoryCenter.swift
//  Psyche
//

import UserNotifications

final class NotificationCategoryCenter {
    static let shared = NotificationCategoryCenter()

    private let lock = NSLock()
    private var categories: [String: UNNotificationCategory] = [:]

    /// Add or replace categories by identifier, then apply the full set.
    func register(_ newCategories: [UNNotificationCategory]) {
        lock.lock()
        for c in newCategories { categories[c.identifier] = c }
        let all = Set(categories.values)
        lock.unlock()
        UNUserNotificationCenter.current().setNotificationCategories(all)
    }

    /// Remove categories by identifier, then apply the full set.
    func remove(identifiers: [String]) {
        lock.lock()
        var changed = false
        for id in identifiers where categories.removeValue(forKey: id) != nil { changed = true }
        let all = Set(categories.values)
        lock.unlock()
        if changed { UNUserNotificationCenter.current().setNotificationCategories(all) }
    }

    var registeredIdentifiers: [String] {
        lock.lock(); defer { lock.unlock() }
        return categories.keys.sorted()
    }
}
