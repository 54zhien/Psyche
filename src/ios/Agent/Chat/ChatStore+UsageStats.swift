//
//  ChatStore+UsageStats.swift
//  Psyche
//

import Foundation
import SQLite3
import SwiftAnthropic
import UIKit
import os.log

extension ChatStore {
    // MARK: - Usage Statistics

    /// A single usage record from a message with token usage data.
    struct UsageRecord {
        let modelId: String
        let sessionId: String
        let date: Date
        let usage: StoredTokenUsage
        /// Display name captured at write time.
        let modelDisplayName: String?
        /// `ProviderType` rawValue captured at write time.
        let providerType: String?
        /// True when this row carries a per-message snapshot.
        let hasSnapshot: Bool
    }

    /// Fetch all messages that have token usage, joined with their session's model_id.
    func fetchUsageStats() -> [UsageRecord] {
        let sql = """
            SELECT COALESCE(m.model_id, s.model_id), m.token_usage, m.created_at, m.session_id,
                   m.model_display_name, m.provider_type, (m.model_id IS NOT NULL)
            FROM messages m LEFT JOIN sessions s ON m.session_id = s.id
            WHERE m.token_usage IS NOT NULL
        """
        var stmt: OpaquePointer?
        var records: [UsageRecord] = []

        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
            while sqlite3_step(stmt) == SQLITE_ROW {
                let modelId = sqlite3_column_text(stmt, 0).map { String(cString: $0) } ?? ""
                guard let usagePtr = sqlite3_column_text(stmt, 1) else { continue }
                let usageStr = String(cString: usagePtr)
                let createdAt = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 2))
                let sessionId = sqlite3_column_text(stmt, 3).map { String(cString: $0) } ?? ""
                let displayName = sqlite3_column_text(stmt, 4).map { String(cString: $0) }
                let providerType = sqlite3_column_text(stmt, 5).map { String(cString: $0) }
                let hasSnapshot = sqlite3_column_int(stmt, 6) != 0

                guard let usageData = usageStr.data(using: .utf8),
                      let usage = try? JSONDecoder().decode(StoredTokenUsage.self, from: usageData) else {
                    continue
                }

                records.append(UsageRecord(
                    modelId: modelId, sessionId: sessionId,
                    date: createdAt, usage: usage,
                    modelDisplayName: displayName, providerType: providerType,
                    hasSnapshot: hasSnapshot
                ))
            }
        }
        sqlite3_finalize(stmt)
        return records
    }

    /// Return the model_id most frequently used (by message count with token usage) since `date`.
    func fetchMostUsedModelId(since date: Date) -> String? {
        let sql = """
            SELECT COALESCE(m.model_id, s.model_id) AS mid, COUNT(*) as cnt
            FROM messages m JOIN sessions s ON m.session_id = s.id
            WHERE m.created_at >= ? AND m.token_usage IS NOT NULL
            GROUP BY mid
            ORDER BY cnt DESC
            LIMIT 1
        """
        var stmt: OpaquePointer?
        var result: String?
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
            sqlite3_bind_double(stmt, 1, date.timeIntervalSince1970)
            if sqlite3_step(stmt) == SQLITE_ROW,
               let cStr = sqlite3_column_text(stmt, 0) {
                result = String(cString: cStr)
            }
        }
        sqlite3_finalize(stmt)
        return result
    }
}
