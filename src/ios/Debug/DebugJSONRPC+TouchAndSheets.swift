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
        func localResultUsedCoordinateFallback(_ result: [String: Any]) -> Bool {
            guard let via = result["via"] as? String else { return false }
            if via == "coordinate" { return true }
            if via.hasSuffix("→coordinate") { return true }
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

    /// URL of iCTRL's JSON-RPC endpoint on this device. iCTRL is a co- installed XCTest automation service
    /// (bundle com.psyche.ictrl, port 8200).
    static let ictrlRPCURL = URL(string: "http://127.0.0.1:8200/rpc")!

    /// Try iCTRL's find_and_tap.
    static func forwardTapToICTRL(params: [String: Any]) async -> [String: Any]? {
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
            if http.statusCode == 200, let result = obj["result"] as? [String: Any] {
                var out = result
                out["ok"] = true
                out["via"] = "ictrl"
                out["strategy"] = strategy
                return out
            }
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
            return nil
        }
    }

    /// Race a MainActor.run against a wall-clock deadline.
    static func withMainActorTimeout(strategy: String,
                                     seconds: Double = 3.0,
                                     _ body: @escaping @MainActor () -> [String: Any]) async -> [String: Any] {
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

    /// Walk a UICollectionViewCell subtree looking for something whose activation actually fires the
    /// SwiftUI row handler.
    @MainActor
    static func activateCellOrDescendant(_ root: UIView) -> String? {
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

    /// Resolve a target via the lookup closure, then escalate to an ancestor that will actually respond
    /// before invoking.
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
            var sendReason: NSString?
            if !PsycheCatchObjCException({ control.sendActions(for: .touchUpInside) }, &sendReason) {
                AppLogger(category: "DebugServer").error("[debug.tap] sendActions raised NSException (caught): \(sendReason ?? "?")")
                return ["ok": false, "strategy": strategy,
                        "error": "target action raised NSException: \(sendReason ?? "?")"]
            }
        case .collectionCell(let cv, let indexPath, let cell):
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

    /// debug.openSession - bring a specific chat session to the foreground.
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

    /// debug.agent.openToolSheet - open the regular tool sheet (ToolLiveSheet + HelperDetailCard) for the
    /// LAST delegate_task block of `sessionId`, i.e. what a tap on the inline block or the tool bar opens.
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

    /// debug.helper.openSheet - open the read-only helper mirror sheet for a child session on whatever chat
    /// is on screen.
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

    /// debug.scrollOffset - read or SET the chat collection view's contentOffset.y directly.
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
