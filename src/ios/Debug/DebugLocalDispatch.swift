#if DEBUG
import Foundation

/// In-process bridge for the `psyche-debug` CLI offload.
@objc public final class DebugLocalDispatch: NSObject {

    @objc(sharedInstance)
    public static let shared = DebugLocalDispatch()

    private let lock = NSLock()
    private var _rpc: DebugJSONRPC?

    private override init() {
        super.init()
    }

    /// Lazily build a shared `DebugJSONRPC` on the main actor.
    private func rpc() -> DebugJSONRPC {
        lock.lock()
        defer { lock.unlock() }
        if let existing = _rpc { return existing }
        let r: DebugJSONRPC
        if Thread.isMainThread {
            r = MainActor.assumeIsolated {
                DebugJSONRPC(inspector: DebugViewInspector())
            }
        } else {
            r = DispatchQueue.main.sync {
                MainActor.assumeIsolated {
                    DebugJSONRPC(inspector: DebugViewInspector())
                }
            }
        }
        _rpc = r
        return r
    }

    /// Synchronously dispatch a JSON-RPC envelope and return the response.
    @objc public func dispatch(envelopeJSON: String) -> String {
        if Thread.isMainThread {
            return Self.mainThreadErrorJSON()
        }
        let rpc = self.rpc()
        let sem = DispatchSemaphore(value: 0)
        var out: String = ""
        Task.detached {
            let resp = await rpc.handle(json: envelopeJSON)
            out = resp
            sem.signal()
        }
        sem.wait()
        return out
    }

    private static func mainThreadErrorJSON() -> String {
        return #"{"jsonrpc":"2.0","id":null,"error":{"code":-32000,"message":"DebugLocalDispatch invoked on main thread (would deadlock); call from a background queue."}}"#
    }
}
#endif
