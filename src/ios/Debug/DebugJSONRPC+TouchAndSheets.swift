#if DEBUG
import Foundation
import WebKit
import UIKit
import CloudKit
import AVFoundation
import SQLite3

extension DebugJSONRPC {
    // MARK: - Touch / Input / Scroll Handlers

    func handleTap(params: [String: Any]) async throws -> Any {
        // Priority: identifier > label > text (partial) > address > x/y. The
        // accessibility-based paths sidestep the SwiftUI hit-test problem —
        // a synthetic UITouch dispatched at a coordinate often lands on the
        // containing ListCollectionViewCell but never reaches SwiftUI's
        // internal tap gesture. `accessibilityActivate()` DOES reach it,
        // because SwiftUI's Button/onTapGesture wire that up directly.
        //
        // Outer timeout: even though the inspector's walk is budget-bounded
        // internally (1.5s), an already-stuck main thread from prior work
        // could still delay THIS request's MainActor hop indefinitely. We
        // wrap the whole hop in a race against a 3s deadline so the client
        // ALWAYS gets a response within a bounded time.
        //
        // First-line strategy for text/label/identifier: forward to iCTRL's
        // find_and_tap RPC on 127.0.0.1:8200. iCTRL is a UI test bundle so
        // it has XCUIElement.tap(), which drives the OS's real touch
        // pipeline and works on SwiftUI Lists / hosting-view content that
        // PsycheApp's app-embedded synthesis can't reach. iCTRL's isLoopback
        // check bypasses its bearer auth for us. If iCTRL isn't running (or
        // returns "no element found") we fall through to the existing app-
        // embedded escalation ladder — behaviour unchanged when the tool
        // isn't installed.
        // Order of preference for element-lookup taps:
        // 1. App-embedded ladder FIRST. If it engages `accessibilityActivate`
        //    (buttons, .button-trait AX nodes), `didSelectItemAt`, or
        //    UIControl.sendActions, the button's REAL handler runs — this is
        //    what worked for the "Default Models" toolbar chip.
        // 2. Only if the local ladder falls back to synthesized coordinate
        //    tap (`via` starts with "coordinate" or ends with
        //    "→coordinate(...)"), we escalate to iCTRL's XCUIElement.tap.
        //    That's the path for SwiftUI List rows / hosting-view content
        //    whose activation isn't published via the accessibility API.
        // 3. If iCTRL is unreachable or reports no matching element, the
        //    local result (the synthesized-tap envelope) is returned as-is.
        func localResultUsedCoordinateFallback(_ result: [String: Any]) -> Bool {
            guard let via = result["via"] as? String else { return false }
            if via == "coordinate" { return true }
            if via.hasSuffix("→coordinate") { return true }
            // Also matches "collectionCell:1-0→coordinate(207,541)" etc.
            if via.contains("→coordinate(") { return true }
            return false
        }
        func tryICTRLThenReturn(local: [String: Any]) async -> Any {
            if localResultUsedCoordinateFallback(local),
               let forwarded = await Self.forwardTapToICTRL(params: params) {
                return forwarded
            }
            return local
        }

        if let identifier = params["identifier"] as? String, !identifier.isEmpty {
            let local = await Self.withMainActorTimeout(strategy: "identifier=\(identifier)") {
                self.performTargetTap(strategy: "identifier=\(identifier)") {
                    self.inspector.findTarget(identifier: identifier)
                }
            }
            return await tryICTRLThenReturn(local: local)
        }
        if let label = params["label"] as? String, !label.isEmpty {
            let local = await Self.withMainActorTimeout(strategy: "label=\(label)") {
                self.performTargetTap(strategy: "label=\(label)") {
                    self.inspector.findTarget(text: label, partial: false)
                }
            }
            return await tryICTRLThenReturn(local: local)
        }
        if let text = params["text"] as? String, !text.isEmpty {
            let partial = (params["partial"] as? Bool) ?? true
            let local = await Self.withMainActorTimeout(strategy: "text=\(text) partial=\(partial)") {
                self.performTargetTap(strategy: "text=\(text) partial=\(partial)") {
                    self.inspector.findTarget(text: text, partial: partial)
                }
            }
            return await tryICTRLThenReturn(local: local)
        }

        guard let x = params["x"] as? Double, let y = params["y"] as? Double else {
            throw RPCError(code: -32602, message: "Invalid params: pass 'identifier', 'label', 'text' (with optional 'partial'), or numeric 'x' + 'y'")
        }
        let point = CGPoint(x: x, y: y)

        // Optional: tap on a specific view by address
        if let address = params["address"] as? String, !address.isEmpty {
            return await MainActor.run {
                guard let view = self.inspector.findView(byAddress: address) else {
                    return ["ok": false, "error": "View not found at address \(address)"] as [String: Any]
                }
                AutoTouch.simulateTap(at: point, in: view)
                return ["ok": true, "point": ["x": x, "y": y], "view": address, "via": "coordinate"] as [String: Any]
            }
        }

        await MainActor.run {
            AutoTouch.simulateTap(at: point, in: nil)
        }
        return ["ok": true, "point": ["x": x, "y": y], "via": "coordinate"] as [String: Any]
    }

    /// URL of iCTRL's JSON-RPC endpoint on this device. iCTRL is a co-
    /// installed XCTest automation service (bundle com.psyche.ictrl,
    /// port 8200). It runs inside a UI test runner so it can drive
    /// XCUIElement.tap() — which we can't from the app process.
    /// Loopback auth exemption on iCTRL side means we don't send a token.
    static let ictrlRPCURL = URL(string: "http://127.0.0.1:8200/rpc")!

    /// Try iCTRL's find_and_tap. Maps our tap params to iCTRL's schema:
    ///   identifier / label → element_id + match:"exact"
    ///   text[, partial]    → element_id + match:"contains" | "exact"
    /// Returns iCTRL's result envelope when the call succeeded (with a
    /// synthesised via:"ictrl" so callers can see the mechanism). Returns
    /// nil when iCTRL isn't reachable or replied that no element matched
    /// — so the caller falls through to the app-embedded escalation.
    static func forwardTapToICTRL(params: [String: Any]) async -> [String: Any]? {
        // Assemble find_and_tap params from whichever field was supplied.
        var elementId: String = ""
        var matchMode: String = "exact"
        var strategy: String = ""
        if let identifier = params["identifier"] as? String, !identifier.isEmpty {
            elementId = identifier; strategy = "identifier=\(identifier)"
        } else if let label = params["label"] as? String, !label.isEmpty {
            elementId = label; strategy = "label=\(label)"
        } else if let text = params["text"] as? String, !text.isEmpty {
            let partial = (params["partial"] as? Bool) ?? true
            elementId = text
            matchMode = partial ? "contains" : "exact"
            strategy = "text=\(text) partial=\(partial)"
        } else {
            return nil
        }

        // iCTRL defaults to querying whatever app is currently bound (or
        // SpringBoard if none). Since debug.tap is called BY PsycheApp asking
        // to tap something in ITSELF, pin the query to our own bundle id
        // unless the caller explicitly overrides via ictrl_bundle_id.
        let bundleId = (params["ictrl_bundle_id"] as? String) ?? Bundle.main.bundleIdentifier ?? "com.imzhien.psyche"
        let rpcParams: [String: Any] = [
            "element_id": elementId,
            "match": matchMode,
            "bundle_id": bundleId,
        ]
        let payload: [String: Any] = [
            "jsonrpc": "2.0",
            "id": 1,
            "method": "find_and_tap",
            "params": rpcParams,
        ]
        guard let body = try? JSONSerialization.data(withJSONObject: payload) else { return nil }

        var request = URLRequest(url: ictrlRPCURL)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        // find_and_tap can take up to ~4s (locate + native XCUIElement.tap).
        // Give it 8s total headroom; we still return an error envelope on
        // timeout without hanging the client.
        request.timeoutInterval = 8.0

        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 8.0
        config.timeoutIntervalForResource = 10.0
        config.waitsForConnectivity = false
        let session = URLSession(configuration: config)

        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { return nil }
            guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
            // Success envelope from iCTRL. Return it verbatim with a stamp
            // so debug.tap callers can see the mechanism.
            if http.statusCode == 200, let result = obj["result"] as? [String: Any] {
                var out = result
                out["ok"] = true
                out["via"] = "ictrl"
                out["strategy"] = strategy
                return out
            }
            // iCTRL replied but couldn't tap (bad token, no element, etc.).
            // "No element matching" → nil so we retry with the app-embedded
            // path. Anything else we surface so the caller sees why iCTRL
            // rejected (auth failure, invalid params, method missing).
            if let err = obj["error"] as? [String: Any],
               let msg = err["message"] as? String {
                if msg.contains("no element matching") || msg.contains("No element matching") {
                    return nil
                }
                return [
                    "ok": false, "via": "ictrl", "strategy": strategy,
                    "error": "ictrl: \(msg)",
                    "ictrl_status": http.statusCode,
                ]
            }
            return nil
        } catch {
            // Connection refused / timeout / DNS — iCTRL isn't running.
            return nil
        }
    }

    /// Race a MainActor.run against a wall-clock deadline. If the main-actor
    /// work doesn't finish within the timeout, return an "ok:false, timeout"
    /// envelope so the client's RPC returns fast instead of hanging.
    ///
    /// Note: this can't ABORT main-thread work — Swift/Obj-C UI code isn't
    /// cancellable mid-call. What it does is stop THIS RPC's response from
    /// waiting on it. The stuck main thread will eventually finish (or crash
    /// the process); either way the client isn't held hostage.
    static func withMainActorTimeout(strategy: String,
                                     seconds: Double = 3.0,
                                     _ body: @escaping @MainActor () -> [String: Any]) async -> [String: Any] {
        // Kick off the main-actor work and a sleep in parallel; take whichever
        // finishes first. TaskGroup handles cleanup of the loser.
        return await withTaskGroup(of: (kind: String, value: [String: Any]).self) { group in
            group.addTask {
                let result = await MainActor.run { body() }
                return ("done", result)
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                return ("timeout", [
                    "ok": false,
                    "strategy": strategy,
                    "error": "main thread busy — request timed out after \(seconds)s; try 'identifier' if you know one, or fall back to x/y",
                    "timedOutAfter": seconds,
                ] as [String: Any])
            }
            defer { group.cancelAll() }
            if let first = await group.next() {
                return first.value
            }
            return ["ok": false, "strategy": strategy, "error": "task group returned nothing"] as [String: Any]
        }
    }

    /// Walk a UICollectionViewCell subtree looking for something whose
    /// activation actually fires the SwiftUI row handler. We try, per node:
    ///   1. accessibilityActivate() — public; SwiftUI Buttons implement it.
    ///   2. _accessibilityActivate — private VoiceOver hook; SwiftUI's
    ///      internal cell hosting view implements this even for List rows
    ///      that don't publish `.button` traits.
    ///   3. Any accessibilityCustomActions[0] — Apple-recommended when a row
    ///      has a primary action but isn't a Button (e.g. List rows with
    ///      selection binding).
    /// Returns which mechanism won (or nil if nothing accepted). Capped at
    /// 32 nodes for safety — a SwiftUI row is a handful of views.
    @MainActor
    static func activateCellOrDescendant(_ root: UIView) -> String? {
        // [T-ios-debugtap-nsexception-abort] Every activation below hands
        // control to arbitrary UIKit/SwiftUI accessibility machinery that can
        // raise NSExceptions (device crash 2026-07-23 20:41, Build 1.11(1):
        // customAction target.perform → Foundation recursion → NSException →
        // abort, taking the whole app down from a debug-server tap RPC fired
        // during launch). Swift can't catch ObjC exceptions — run each
        // invocation under PsycheCatchObjCException and treat a raise as
        // "this node didn't activate" instead of terminating the process.
        var stack: [UIView] = [root]
        var visits = 0
        var caughtReason: NSString?
        func attempt(_ label: String, _ body: () -> Bool) -> Bool {
            var accepted = false
            var reason: NSString?
            let ok = PsycheCatchObjCException({ accepted = body() }, &reason)
            if !ok {
                caughtReason = reason
                AppLogger(category: "DebugServer").error("[debug.tap] \(label) raised NSException (caught): \(reason ?? "?")")
                return false
            }
            return accepted
        }
        while let v = stack.popLast() {
            visits += 1
            if visits > 32 { break }
            if attempt("accessibilityActivate", { v.accessibilityActivate() }) {
                return "accessibilityActivate"
            }
            // Private VoiceOver hook. On iOS 17+, SwiftUI's cell hosting view
            // implements this; the public `accessibilityActivate` doesn't
            // forward to it for non-button rows.
            let sel = NSSelectorFromString("_accessibilityActivate")
            if v.responds(to: sel) {
                if attempt("_accessibilityActivate", { _ = v.perform(sel); return true }) {
                    return "_accessibilityActivate"
                }
            }
            if let actions = v.accessibilityCustomActions, !actions.isEmpty {
                let action = actions[0]
                if let target = action.target, let selector = action.selector as Selector?,
                   target.responds(to: selector) {
                    if attempt("customAction.perform", { _ = target.perform(selector, with: action); return true }) {
                        return "customAction(\(action.name))"
                    }
                } else if let handler = action.actionHandler {
                    if attempt("customAction.handler", { _ = handler(action); return true }) {
                        return "customAction(\(action.name))"
                    }
                }
            }
            for sub in v.subviews { stack.append(sub) }
        }
        _ = caughtReason
        return nil
    }

    /// Resolve a target via the lookup closure, then escalate to an ancestor
    /// that will actually respond before invoking. This matters because a
    /// SwiftUI `Text` inside a `List` row shows up in the accessibility tree
    /// as a `staticText` leaf — activating IT does nothing. The real handler
    /// lives on the `UICollectionViewCell` above, and the collection view's
    /// delegate dispatches selection. See DebugViewInspector.resolveActionable
    /// for the full escalation ladder.
    @MainActor
    func performTargetTap(strategy: String, lookup: () -> DebugViewInspector.TapTarget?) -> [String: Any] {
        guard let target = lookup() else {
            return ["ok": false, "strategy": strategy, "error": "no on-screen element matched"]
        }
        let point = target.screenPoint
        let actionable = self.inspector.resolveActionable(target)
        var via = actionable.description
        switch actionable {
        case .control(let control):
            // sendActions is the exact same call the runtime makes when the
            // user taps a UIButton/UISwitch — no synthetic touch required.
            // Guarded: the invoked handler is arbitrary app code that may
            // raise an ObjC exception Swift can't catch.
            // [T-ios-debugtap-nsexception-abort]
            var sendReason: NSString?
            if !PsycheCatchObjCException({ control.sendActions(for: .touchUpInside) }, &sendReason) {
                AppLogger(category: "DebugServer").error("[debug.tap] sendActions raised NSException (caught): \(sendReason ?? "?")")
                return ["ok": false, "strategy": strategy,
                        "error": "target action raised NSException: \(sendReason ?? "?")"]
            }
        case .collectionCell(let cv, let indexPath, let cell):
            // SwiftUI-backed cells (List / ForEach rows) frequently:
            //  * Return false from shouldSelectItemAt (the collection view's
            //    built-in selection is off because SwiftUI runs its own state).
            //  * Have NO UITapGestureRecognizer we can find — the tap handler
            //    is buried in a SwiftUI-internal recogniser.
            // In that setup neither delegate.didSelectItemAt nor a synthetic
            // UITouch does anything visible. But `accessibilityActivate()` on
            // the CellHostingView (or the cell itself) IS wired: VoiceOver
            // relies on it to activate SwiftUI List rows, so SwiftUI publishes
            // a working handler there. Try that path first.
            //
            // Order:
            //  1. cell.accessibilityActivate() and every direct descendant's
            //     accessibilityActivate() — one of them (the CellHostingView)
            //     usually returns true for SwiftUI rows.
            //  2. Delegate dispatch (works for classic UICollectionView code
            //     that gates via shouldSelectItemAt).
            //  3. Synthetic tap at the cell centre (last resort).
            let indexTag = "\(indexPath.section)-\(indexPath.item)"
            if let mechanism = Self.activateCellOrDescendant(cell) {
                via = "collectionCell:\(indexTag)→\(mechanism)"
            } else {
                let delegate = cv.delegate
                let allowed = delegate?.collectionView?(cv, shouldSelectItemAt: indexPath) ?? true
                if allowed {
                    cv.selectItem(at: indexPath, animated: true, scrollPosition: [])
                    cell.isSelected = true
                    delegate?.collectionView?(cv, didSelectItemAt: indexPath)
                    via = "collectionCell:\(indexTag)→didSelect"
                } else {
                    let centre = cell.convert(CGPoint(x: cell.bounds.midX, y: cell.bounds.midY), to: nil)
                    AutoTouch.simulateTap(at: centre, in: nil)
                    via = "collectionCell:\(indexTag)→coordinate(\(Int(centre.x)),\(Int(centre.y)))"
                }
            }
        case .tableCell(let tv, let indexPath, _):
            let delegate = tv.delegate
            // willSelectRowAt returns the target IndexPath (possibly a
            // different one, or nil to cancel).
            let target = delegate?.tableView?(tv, willSelectRowAt: indexPath) ?? indexPath
            tv.selectRow(at: target, animated: true, scrollPosition: .none)
            delegate?.tableView?(tv, didSelectRowAt: target)
        case .buttonElement(let element):
            if !element.accessibilityActivate() {
                AutoTouch.simulateTap(at: point, in: nil)
                via = "buttonElement→coordinate"
            }
        case .activatableView(let view):
            if !view.accessibilityActivate() {
                AutoTouch.simulateTap(at: point, in: nil)
                via = "activatableView→coordinate"
            }
        case .coordinate:
            AutoTouch.simulateTap(at: point, in: nil)
        }
        return [
            "ok": true,
            "strategy": strategy,
            "via": via,
            "point": ["x": point.x, "y": point.y],
        ]
    }

    func handleInputText(params: [String: Any]) async throws -> Any {
        guard let text = params["text"] as? String, !text.isEmpty else {
            throw RPCError(code: -32602, message: "Invalid params: 'text' (string) is required")
        }
        let ok = await MainActor.run {
            AutoTouch.inputText(text)
        }
        return ["ok": ok, "length": text.count] as [String: Any]
    }

    func handleScroll(params: [String: Any]) async throws -> Any {
        guard let x = params["x"] as? Double, let y = params["y"] as? Double else {
            throw RPCError(code: -32602, message: "Invalid params: 'x' and 'y' (start point) are required")
        }
        let deltaX = params["deltaX"] as? Double ?? 0.0
        let deltaY = params["deltaY"] as? Double ?? 0.0

        if deltaX == 0 && deltaY == 0 {
            throw RPCError(code: -32602, message: "Invalid params: at least one of 'deltaX' or 'deltaY' must be non-zero")
        }

        await MainActor.run {
            AutoTouch.simulateScroll(at: CGPoint(x: x, y: y),
                                     deltaX: CGFloat(deltaX),
                                     deltaY: CGFloat(deltaY),
                                     in: nil)
        }
        return ["ok": true, "start": ["x": x, "y": y], "delta": ["x": deltaX, "y": deltaY]] as [String: Any]
    }

    /// debug.openSession — bring a specific chat session to the foreground.
    ///
    /// [T-ios-render-collapse-ca-limit] Photographing a specific conversation
    /// needs the chat view for THAT session actually frontmost.
    /// `debug.screenshot` captures the topmost view, and on iPhone the session
    /// list sits above the chat, so a harness that injects into session X and
    /// then screenshots keeps photographing the list instead. `debug.tap`
    /// cannot fix it: synthetic taps do not resolve against SwiftUI `List`
    /// rows (they miss the hit-test), and a coordinate tap opens whichever
    /// row happens to be at that point — not the session under test.
    ///
    /// This posts the SAME `.openSessionFromIntent` notification that Siri
    /// intents, deep links and the sessions offload already use, so it drives
    /// the app's real navigation path (including the iPhone
    /// `switchToSession` vs iPad `openSession` split) rather than a
    /// debug-only shortcut that could diverge from production behaviour.
    ///
    /// The session id is validated first so a typo fails loudly instead of
    /// posting a notification that silently does nothing.
    /// debug.agentCallback.openSheet — open the detail sheet for an
    /// `<agent_callback>` message. [T-p3-agent-callback-cell] Params:
    /// `text` (the raw callback XML), or `sessionId` — the last callback
    /// message of that (cached, on-screen) session is used. Synthesized taps
    /// cannot reach the SwiftUI cell, so this posts the same notification.
    func handleOpenAgentCallbackSheet(params: [String: Any]) async throws -> Any {
        let callback: AgentCallback? = await MainActor.run {
            if let text = params["text"] as? String, !text.isEmpty {
                return AgentCallback.parse(text)
            }
            guard let sid = params["sessionId"] as? String,
                  let vm = ViewModelCache.shared.get(for: sid) else { return nil }
            return vm.messages.reversed().lazy.compactMap { $0.agentCallback }.first
        }
        guard let callback else {
            throw RPCError(code: -32602, message: "No agent callback message found")
        }
        await MainActor.run {
            NotificationCenter.default.post(name: .openAgentCallback, object: nil,
                                            userInfo: ["callback": callback])
        }
        return ["ok": true, "kind": callback.kind.rawValue, "job": callback.jobId, "status": callback.status]
    }

    /// debug.agent.openToolSheet — open the regular tool sheet (ToolLiveSheet
    /// + HelperDetailCard) for the LAST delegate_task block of `sessionId`,
    /// i.e. what a tap on the inline block or the tool bar opens.
    /// [T-agent-tool-sheet-unified] Synthesized taps cannot reach SwiftUI.
    func handleOpenAgentToolSheet(params: [String: Any]) async throws -> Any {
        guard let sid = params["sessionId"] as? String else {
            throw RPCError(code: -32602, message: "Missing required param: sessionId")
        }
        let block: AssistantBlock? = await MainActor.run {
            guard let vm = ViewModelCache.shared.get(for: sid) else { return nil }
            for msg in vm.messages.reversed() where msg.role == .assistant {
                if let b = msg.blocks.last(where: { if case .delegateTool = $0.kind { return true }; return false }) { return b }
            }
            return nil
        }
        guard let block else { throw RPCError(code: -32602, message: "No delegate_task block in that session") }
        await MainActor.run {
            NotificationCenter.default.post(name: .openAgentCallback, object: nil, userInfo: ["block": block])
        }
        return ["ok": true, "toolUseId": block.toolUseId ?? ""]
    }

    /// debug.helper.openSheet — open the read-only helper mirror sheet for a
    /// child session on whatever chat is on screen. [T-p1-delegate-task]
    /// The capsule and the delegate block are SwiftUI tap targets that the
    /// synthesized-tap ladder cannot reach without iCTRL; this is the same
    /// notification the P2 notification-tap path will post.
    func handleOpenHelperSheet(params: [String: Any]) async throws -> Any {
        guard let childId = params["childSessionId"] as? String, !childId.isEmpty else {
            throw RPCError(code: -32602, message: "Missing required param: childSessionId")
        }
        guard let child = await ChatStore.shared.getSession(childId) else {
            throw RPCError(code: -32602, message: "Session not found: \(childId)")
        }
        let title = AgentJobRegistry.stripChildSessionTitlePrefix(child.title ?? "")
        await MainActor.run {
            NotificationCenter.default.post(name: .openHelperSheet, object: nil,
                                            userInfo: ["childSessionId": childId, "title": title,
                                                       "parentSessionId": child.parentSessionId ?? ""])
        }
        return ["ok": true, "childSessionId": childId, "parentSessionId": child.parentSessionId ?? ""] as [String: Any]
    }

    func handleOpenSession(params: [String: Any]) async throws -> Any {
        guard let sessionId = params["sessionId"] as? String, !sessionId.isEmpty else {
            throw RPCError(code: -32602, message: "Missing required param: sessionId")
        }
        let sessions = await ChatStore.shared.listSessions()
        guard sessions.contains(where: { $0.id == sessionId }) else {
            throw RPCError(code: -32602, message: "Session not found: \(sessionId)")
        }
        await MainActor.run {
            NotificationCenter.default.post(
                name: .openSessionFromIntent,
                object: nil,
                userInfo: ["sessionId": sessionId]
            )
        }
        return ["ok": true, "sessionId": sessionId] as [String: Any]
    }

    /// debug.scrollOffset — read or SET the chat collection view's
    /// contentOffset.y directly.
    ///
    /// [T-ios-render-collapse-ca-limit] `debug.scroll` posts a synthetic pan,
    /// which stalls inside a cell whose layer exceeds the Core Animation
    /// backing limit — exactly the case we need to photograph. Writing
    /// contentOffset bypasses the gesture layer entirely, so a repro harness
    /// can page through a 9700pt+ cell one screen at a time deterministically.
    /// Omit `y` to just read the current position.
    func handleScrollOffset(params: [String: Any]) async throws -> Any {
        return try await MainActor.run {
            var found: UIScrollView?
            func walk(_ v: UIView) {
                if found != nil { return }
                if let sv = v as? UIScrollView, sv.contentSize.height > sv.bounds.height * 1.5 {
                    found = sv
                    return
                }
                for sub in v.subviews { walk(sub) }
            }
            let windows = UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .flatMap { $0.windows }
            for window in windows { walk(window) }
            guard let sv = found else {
                throw RPCError(code: -32000, message: "No scrollable collection view found")
            }
            if let y = params["y"] as? Double {
                // [T-ios-render-collapse-ca-limit] The list coordinator pins the
                // offset to the bottom while `scrollMode == .autoScrolling`, so a
                // plain setContentOffset is snapped back within a frame. Tell the
                // delegate the user is browsing first — same transition a real
                // drag causes — so the requested offset actually sticks.
                if let coord = sv.delegate as? CollectionViewMessageListV3.Coordinator {
                    coord.scrollMode = .userBrowsing
                }
                let maxY = max(0, sv.contentSize.height - sv.bounds.height + sv.adjustedContentInset.bottom)
                let clamped = min(max(CGFloat(y), -sv.adjustedContentInset.top), maxY)
                sv.setContentOffset(CGPoint(x: sv.contentOffset.x, y: clamped), animated: false)
                sv.layoutIfNeeded()
            }
            return [
                "offsetY": Double(sv.contentOffset.y),
                "contentHeight": Double(sv.contentSize.height),
                "boundsHeight": Double(sv.bounds.height),
                "insetTop": Double(sv.adjustedContentInset.top),
                "insetBottom": Double(sv.adjustedContentInset.bottom),
            ] as [String: Any]
        }
    }
}
#endif
