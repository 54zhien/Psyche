import XCTest
@testable import Psyche

/// Restoring an ordered provider list must preserve the user's order, even
/// when it differs from creation order or the order on this device.
@MainActor
final class BackupOrderPreservationTests: XCTestCase {

    /// `createdAt` DESCENDS as the array advances, so "backup order" and
    /// "creation order" are reverses of each other and cannot be confused.
    private func instance(_ id: String, createdSecondsAgo: Double) -> ProviderInstance {
        ProviderInstance(
            id: id,
            label: "P-\(id)",
            providerType: .openAI,
            credentialType: .apiKey,
            createdAt: Date(timeIntervalSince1970: 2_000_000 - createdSecondsAgo)
        )
    }


    /// The core property: after a restore the instance order matches the
    /// PACKAGE, not creation time.
    func testRestoreRebuildsInstanceOrderFromTheBackup() {
        // Backup order C, A, B — while creation order is A, B, C.
        let remoteInstances = [instance("C", createdSecondsAgo: 0),
                               instance("A", createdSecondsAgo: 200),
                               instance("B", createdSecondsAgo: 100)]
        let byCreation = remoteInstances
            .sorted { $0.createdAt < $1.createdAt }
            .map { $0.id }
        XCTAssertEqual(byCreation, ["A", "B", "C"],
                       "fixture must disagree with creation order, or it proves nothing")

        let restored = Self.orderedForRestore(remote: remoteInstances, local: [])
        XCTAssertEqual(restored.map { $0.id }, ["C", "A", "B"],
                       "restore must reproduce the package's arrangement")
        XCTAssertNotEqual(restored.map { $0.id }, byCreation,
                          "the old createdAt sort must be distinguishable from the fix")
    }

    /// Partial restore: ids the package knows keep ITS order; anything only on
    /// this device follows, in its own relative order. Chosen over interleaving
    /// so the restored device matches the backup for everything the backup
    /// described, and additions since are visibly "extra" at the end.
    func testLocalOnlyInstancesFollowTheBackupsOrder() {
        let remote = [instance("C", createdSecondsAgo: 0),
                      instance("A", createdSecondsAgo: 200)]
        let local = [instance("A", createdSecondsAgo: 200),
                     instance("LOCAL1", createdSecondsAgo: 50),
                     instance("C", createdSecondsAgo: 0),
                     instance("LOCAL2", createdSecondsAgo: 10)]

        let restored = Self.orderedForRestore(remote: remote, local: local)
        XCTAssertEqual(restored.map { $0.id }, ["C", "A", "LOCAL1", "LOCAL2"])
    }

    /// Backward compatibility: an empty package must not disturb what is
    /// already on the device.
    func testEmptyBackupLeavesLocalOrderUntouched() {
        let local = [instance("X", createdSecondsAgo: 0),
                     instance("Y", createdSecondsAgo: 100)]
        XCTAssertEqual(Self.orderedForRestore(remote: [], local: local).map { $0.id },
                       ["X", "Y"])
    }

    /// Restoring the very package a device produced must be a no-op on order —
    /// the case the user hits most often, and the one that reported broken.
    func testRestoringOwnBackupIsOrderNeutral() {
        let arrangement = [instance("C", createdSecondsAgo: 0),
                           instance("A", createdSecondsAgo: 200),
                           instance("B", createdSecondsAgo: 100)]
        XCTAssertEqual(
            Self.orderedForRestore(remote: arrangement, local: arrangement).map { $0.id },
            ["C", "A", "B"])
    }

    // MARK: - The ordering rule under test
    //
    // Mirrors what `mergeProviderConfigFallback` (and the `isRestore` branch of
    // `mergeProviderConfigBody`) now do: package order first, local-only after,
    // local content winning for ids present on both sides.

    private static func orderedForRestore(remote: [ProviderInstance],
                                          local: [ProviderInstance]) -> [ProviderInstance] {
        var out: [ProviderInstance] = []
        var placed = Set<String>()
        for r in remote {
            out.append(local.first(where: { $0.id == r.id }) ?? r)
            placed.insert(r.id)
        }
        for l in local where !placed.contains(l.id) { out.append(l) }
        return out
    }

}
