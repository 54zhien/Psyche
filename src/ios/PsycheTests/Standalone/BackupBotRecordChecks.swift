//
//  BackupBotRecordChecks.swift
//  PsycheTests - standalone wire-format checks for BackupBotRecord
//
//  Runs with:
//    xcrun swiftc src/ios/Agent/Bots/BotModels.swift \
//      src/ios/Agent/Backup/BackupBotRecord.swift \
//      src/ios/PsycheTests/Standalone/BackupBotRecordChecks.swift \
//      -o /tmp/psyche-backup-bot-record-checks
//
//  Foundation only on purpose, like BotPhase1Checks.
//

import Foundation

@main
enum BackupBotRecordChecks {
    nonisolated(unsafe) static var failures = 0

    static func expect(_ condition: Bool, _ message: String) {
        if !condition {
            failures += 1
            print("FAIL: \(message)")
        }
    }

    static func main() {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        let created = Date(timeIntervalSince1970: 1_700_000_000)
        let updated = Date(timeIntervalSince1970: 1_700_000_500)
        let pinned = Date(timeIntervalSince1970: 1_700_000_250)

        let bot = BotProfile(
            id: "bot-backup-1",
            name: "Researcher",
            flatColor: "#7C5CFF",
            roleSummary: "Reads papers",
            isMain: false,
            isPrivate: true,
            pinnedAt: pinned,
            flatShape: .capsule,
            flatExpression: .wary,
            modelIdOverride: "model-x",
            thinkingLevelOverrideRaw: "high",
            toolPolicy: BotToolPolicy(
                shellEnabled: false,
                browserEnabled: true,
                memoryEnabled: false,
                subAgentsEnabled: true,
                allowedMCPServerIds: ["github"],
                allowedSkillIds: ["research"]
            ),
            activeSessionId: "seg-2",
            createdAt: created,
            updatedAt: updated,
            approvalMode: .custom,
            autoApproveRules: .init(ownFileReads: false, readOnlyShell: true, webSearch: false),
            alwaysAllow: ["read_file"],
            toolsOff: ["shell"],
            title: "Analyst",
            description: "Research only",
            playbooks: ["Review"],
            maxThreads: 3
        )

        do {
            let rec = BackupBotRecord(bot)
            let data = try encoder.encode(rec)
            let decoded = try decoder.decode(BackupBotRecord.self, from: data)
            expect(decoded == rec, "BackupBotRecord ISO-8601 JSON round-trip")
            expect(decoded.makeProfile() == bot, "round-tripped profile matches original")

            // §2.2 rule: unknown fields are ignored, missing optional fields get defaults.
            let sparse = Data("""
            {"id":"bot-sparse","futureField":{"nested":[1,2,3]}}
            """.utf8)
            let sparseRec = try decoder.decode(BackupBotRecord.self, from: sparse)
            expect(sparseRec.id == "bot-sparse", "sparse id decodes")
            expect(sparseRec.name == "Bot", "missing name defaults")
            expect(sparseRec.makeProfile().approvalMode == .ask, "legacy import on a new device asks")
            var legacy = sparseRec
            legacy.id = bot.id
            let merged = legacy.makeProfile(preserving: bot)
            expect(merged.approvalMode == .custom && merged.toolsOff == bot.toolsOff &&
                   merged.toolPolicy == bot.toolPolicy &&
                   merged.autoApproveRules == bot.autoApproveRules && merged.isPrivate,
                   "legacy import preserves local restrictions")
            expect(sparseRec.flatShape == .ghost && sparseRec.flatColor == nil, "unset portraits start from Flat defaults")
            expect(sparseRec.toolPolicy == .default, "missing toolPolicy defaults")
            expect(!sparseRec.makeProfile().isMain, "sparse non-main id is not main")

            // Forging isMain on a non-defaultMainId record must be ignored, while
            // the stable defaultMainId keeps isMain = true even if false on wire.
            let forged = Data(#"{"id":"attacker","isMain":true}"#.utf8)
            let forgedRec = try decoder.decode(BackupBotRecord.self, from: forged)
            expect(!forgedRec.makeProfile().isMain, "non-main id cannot forge isMain")

            let mainWire = Data(#"{"id":"default-main","isMain":false}"#.utf8)
            let mainRec = try decoder.decode(BackupBotRecord.self, from: mainWire)
            expect(mainRec.makeProfile().isMain, "default-main id stays isMain")
        } catch {
            failures += 1
            print("FAIL: unexpected error: \(error)")
        }

        if failures > 0 {
            print("\(failures) BackupBotRecord check(s) failed.")
            exit(1)
        }
        print("BackupBotRecord checks passed.")
    }
}
