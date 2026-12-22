import Foundation

/// LAN transport - Bonjour-discovered peers + WebSocket push. v2 first release ships only this
/// skeleton: protocol conformance compiles and the type can be referenced, but no method actually does
/// work.
final class LANTransport: SyncTransport {
    let name = "LAN"

    /// Capability vector reflects what a fully-implemented LANTransport would offer.
    let capabilities: TransportCapabilities = [.pushObserve, .conflictDetect]

    /// Set to true once a real implementation lands.
    static let isImplemented: Bool = false

    func start() async throws {
        preconditionFailure("LANTransport not yet implemented (P2 skeleton — fill in P-LAN)")
    }

    func stop() async {
    }

    func send(_ batch: SyncOutboundBatch, trigger: SyncSendTrigger) async throws -> [SyncOutcome] {
        preconditionFailure("LANTransport not yet implemented")
    }

    func observe(handler: @escaping (SyncInboundBatch) -> Void) {
        _ = handler
    }

    func fullFetch(trigger: SyncFetchTrigger) async throws -> SyncInboundBatch {
        preconditionFailure("LANTransport not yet implemented")
    }

    func fetchChanges(trigger: SyncFetchTrigger) async throws -> SyncInboundBatch {
        preconditionFailure("LANTransport not yet implemented")
    }

    func delete(_ ids: [SyncRecordID]) async throws -> [SyncOutcome] {
        preconditionFailure("LANTransport not yet implemented")
    }
}
