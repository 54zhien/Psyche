import Foundation

private let logger = AppLogger(category: "Rclone")

/// Swift access to the bundled rclone library.
enum RcloneBridge {

    /// rclone's RPC returns an HTTP-style status; anything but 200 is a failure.
    struct RPCError: LocalizedError {
        let status: Int
        let payload: String
        var errorDescription: String? {
            if let d = payload.data(using: .utf8),
               let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
               let msg = o["error"] as? String {
                return msg
            }
            return "rclone RPC failed (status \(status))"
        }
    }

    private static var initialised = false

    /// Idempotent.
    static func initializeIfNeeded() {
        guard !initialised else { return }
        PsycheRcloneInitialize()
        initialised = true
        applyGlobalOptions()
        logger.info("[Rclone] initialised")
    }

    /// rclone's defaults are tuned for a desktop batch job, not a phone.
    static func applyGlobalOptions() {
        let opts: [String: Any] = [
            "Timeout": Int(Self.ioTimeout * 1_000_000_000),
            "ConnectTimeout": Int(Self.connectTimeout * 1_000_000_000),
            "LowLevelRetries": 1,
            "Retries": 1,
        ]
        do {
            _ = try rpcUnchecked("options/set", ["main": opts])
            logger.info("[Rclone] timeouts set: connect=\(Int(Self.connectTimeout))s io=\(Int(Self.ioTimeout))s")
        } catch {
            logger.warning("[Rclone] couldn't set timeouts: \(error.localizedDescription)")
        }
    }

    /// How long to wait for a server to accept a connection.
    static let connectTimeout: TimeInterval = 20

    /// [T-backup-webdav-response-deadline] rclone's `Timeout`, which becomes Go's
    /// `http.Transport.ResponseHeaderTimeout` (fs/fshttp/http.go:237).
    ///
    /// It is NOT a stall timeout. The timer starts once the request body has
    /// been fully written and is a FLAT deadline that never resets while the
    /// server is working (x/net/http2/transport.go ~1187, and net/http's own
    /// HTTP/1.1 path behaves the same way). For an unchunked WebDAV `PUT` that
    /// means one thing:
    ///
    ///     the server must produce response headers within this budget AFTER
    ///     receiving every byte.
    ///
    /// The old value was 45s, documented as "how long a transfer may stall".
    /// That reading is wrong, and it made a whole class of perfectly healthy
    /// servers fail deterministically: an AList/OpenList gateway that relays to
    /// a cloud drive must receive the entire file, re-upload it to the cloud
    /// API, and only then answer. For a 31MB backup that is routinely over a
    /// minute of silence with nothing wrong.
    ///
    /// Field report 2026-09-22 (openlist.fsin.fun, `/dav/189/` = a 189 cloud
    /// mount): every backup failed with
    ///     unchunked simple update failed: Put "…": http2: timeout awaiting
    ///     response headers
    /// while the UI showed 3.1 MB/s — the bytes crossed in ~10s; only the
    /// server's post-upload processing exceeded 45s.
    ///
    /// Reproduced and fixed under measurement (rclone v1.75.0 + these exact
    /// options, against a WebDAV server stalled 60s after the body landed):
    ///
    ///     Timeout=45s  → fails at 46.1s, byte-identical error
    ///     Timeout=300s → succeeds at 60.1s
    ///     Timeout=45s + DisableHTTP2 → still fails at 46.1s (only the message
    ///                   changes to "net/http:"), so HTTP/2 is NOT the cause
    ///                   and disabling it is not a fix.
    ///
    /// 300s is rclone's own default. A per-size deadline was considered and
    /// rejected: the delay tracks the BACKEND (a local-disk mount answers a
    /// 100MB PUT in ~5ms and does not grow with size; a cloud relay takes
    /// minutes), not the byte count, so there is no honest formula. The escape
    /// hatch for a genuinely wedged transfer is Cancel, which
    /// `RcloneTransfer.upload` now implements via `job/stop`.
    static let ioTimeout: TimeInterval = 300

    /// Whether to accept self-signed / untrusted TLS certificates.
    static func setInsecureTLS(_ allow: Bool) {
        do {
            _ = try rpcUnchecked("options/set", ["main": ["InsecureSkipVerify": allow]])
            logger.info("[Rclone] TLS certificate verification \(allow ? "DISABLED" : "enabled")")
        } catch {
            logger.warning("[Rclone] couldn't set TLS option: \(error.localizedDescription)")
        }
    }

    /// `rpc` without the initialise guard - for calls made DURING initialisation, which would otherwise
    /// recurse.
    @discardableResult
    private static func rpcUnchecked(_ method: String,
                                     _ params: [String: Any] = [:]) throws -> [String: Any] {
        let input = String(data: try JSONSerialization.data(withJSONObject: params),
                           encoding: .utf8) ?? "{}"
        let cMethod = strdup(method)
        let cInput = strdup(input)
        defer { free(cMethod); free(cInput) }
        var status: Int32 = 0
        guard let raw = PsycheRcloneRPC(cMethod, cInput, &status) else {
            throw RPCError(status: -1, payload: "")
        }
        defer { PsycheRcloneFreeString(raw) }
        let out = String(cString: raw)
        guard status == 200 else { throw RPCError(status: Int(status), payload: out) }
        guard let d = out.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any]
        else { return [:] }
        return obj
    }

    /// One RPC call. `params` is encoded to JSON; the reply is decoded from it.
    @discardableResult
    static func rpc(_ method: String, _ params: [String: Any] = [:]) throws -> [String: Any] {
        initializeIfNeeded()

        let input = String(
            data: try JSONSerialization.data(withJSONObject: params),
            encoding: .utf8) ?? "{}"

        let cMethod = strdup(method)
        let cInput = strdup(input)
        defer { free(cMethod); free(cInput) }

        var status: Int32 = 0
        guard let raw = PsycheRcloneRPC(cMethod, cInput, &status) else {
            throw RPCError(status: -1, payload: "")
        }
        defer { PsycheRcloneFreeString(raw) }
        let out = String(cString: raw)

        guard status == 200 else { throw RPCError(status: Int(status), payload: out) }
        guard let d = out.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any]
        else { return [:] }
        return obj
    }

    /// Stage 0 smoke test: prove the Go runtime starts and answers on-device.
    static func smokeTest() -> String {
        do {
            let v = try rpc("core/version")
            let version = v["version"] as? String ?? "?"
            let goVersion = v["goVersion"] as? String ?? "?"
            let arch = v["arch"] as? String ?? "?"
            logger.info("[Rclone] smoke OK version=\(version) go=\(goVersion) arch=\(arch)")
            return "rclone \(version) (\(goVersion), \(arch))"
        } catch {
            logger.error("[Rclone] smoke FAILED: \(error.localizedDescription)")
            return "FAILED: \(error.localizedDescription)"
        }
    }

    /// Backends actually compiled in - confirms the trim did what it claims.
    static func supportedBackends() -> [String] {
        guard let out = try? rpc("config/providers"),
              let providers = out["providers"] as? [[String: Any]] else { return [] }
        return providers.compactMap { $0["Name"] as? String }.sorted()
    }
}
