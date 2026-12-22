import Foundation

private let logger = AppLogger(category: "AIChatVM")

// MARK: - Command Execution (ISHShellExecutor)

extension AIChatViewModel {

    // MARK: - Command Execution (ISHShellExecutor)

    /// Result of command execution containing output text and exit code.
    struct CommandResult {
        let output: String
        let exitCode: Int
    }

    /// Execute a command via ISHExecutionCoordinator (serialized, mount-safe).
    func executeCommand(_ command: String, timeout: TimeInterval? = nil, lineCallback: @escaping (String) -> Void) async throws -> CommandResult {
        let effectiveTimeout = timeout ?? defaultCommandTimeout
        logger.info("Executing command via coordinator (timeout: \(Int(effectiveTimeout))s): \(command)")

        guard let sid = fsSessionId else {
            return CommandResult(output: "Error: no session", exitCode: -1)
        }

        let bashism = BashismDetector.detect(command)
        var bashReminder: String? = nil
        if bashism.needsBash {
            let outcome = await OnDemandBash.shared.ensureBash(executor: ishExecutor(sessionId: sid))
            switch outcome {
            case .available:
                if bashism.mustSwitchInterpreter {
                    return try await runViaBash(command, sessionId: sid, timeout: effectiveTimeout,
                                                lineCallback: lineCallback)
                }
            case .unavailable(let reason):
                bashReminder = BashismReminder.build(hits: bashism.hits, installFailure: reason)
            }
        }
        return try await runWithReminder(command, sessionId: sid, timeout: effectiveTimeout,
                                         reminder: bashReminder, silentClass: bashism.hasSilent,
                                         lineCallback: lineCallback)
    }

    /// Executor adapter handing OnDemandBash a way to run guest commands.
    private func ishExecutor(sessionId sid: String) -> OnDemandBash.Executor {
        OnDemandBash.Executor(run: { command, timeout in
            let r = try? await ISHExecutionCoordinator.shared.execute(
                sessionId: sid, command: command, timeout: timeout,
                lineCallback: { _ in }, pidCallback: { _ in })
            return r?.exitCode ?? -1
        })
    }

    /// Sentinel exit code the bash wrapper returns when bash is missing at run time (distinguishes "bash
    /// gone" from a script that legitimately exits 127). 119 is otherwise unused by our commands.
    private static let bashMissingSentinel = 119

    /// Run `script` under bash by self-writing it in the guest (M3): base64 → decode to a per-pid temp file
    /// → `bash file` → capture rc → delete.
    private func runViaBash(_ script: String, sessionId sid: String,
                            timeout: TimeInterval,
                            lineCallback: @escaping (String) -> Void,
                            allowReinstall: Bool = true) async throws -> CommandResult {
        let normalized = script.hasSuffix("\n") ? script : script + "\n"
        let b64 = Data(normalized.utf8).base64EncodedString()
        let f = "/tmp/.psyche-exec-$$.sh"
        let wrapped = "command -v bash >/dev/null 2>&1 || exit \(Self.bashMissingSentinel); "
            + "printf %s '\(b64)' | base64 -d > \(f) && bash \(f); rc=$?; rm -f \(f); exit $rc"
        let result = try await runRaw(wrapped, sessionId: sid, timeout: timeout, lineCallback: lineCallback)

        if result.exitCode == Self.bashMissingSentinel
            || result.exitCode == (Self.bashMissingSentinel << 8) {
            await OnDemandBash.shared.markDisappeared()
            if allowReinstall {
                let outcome = await OnDemandBash.shared.ensureBash(executor: ishExecutor(sessionId: sid))
                if case .available = outcome {
                    return try await runViaBash(script, sessionId: sid, timeout: timeout,
                                                lineCallback: lineCallback, allowReinstall: false)
                }
            }
            return try await runRaw(script, sessionId: sid, timeout: timeout, lineCallback: lineCallback)
        }
        return result
    }

    /// Run `command` and, when a bash reminder applies, append it to the output per the §4.2 trigger rules
    /// (non-zero exit, OR any silent-class hit).
    private func runWithReminder(_ command: String, sessionId sid: String,
                                 timeout: TimeInterval, reminder: String?, silentClass: Bool,
                                 lineCallback: @escaping (String) -> Void) async throws -> CommandResult {
        let result = try await runRaw(command, sessionId: sid, timeout: timeout, lineCallback: lineCallback)
        guard let reminder else { return result }
        let shouldAppend = result.exitCode != 0 || silentClass
        guard shouldAppend else { return result }
        return CommandResult(output: result.output + "\n\n" + reminder, exitCode: result.exitCode)
    }

    /// The original coordinator call + output sanitation/truncation, factored out so the bash/sh/reminder
    /// wrappers share one implementation.
    private func runRaw(_ command: String, sessionId sid: String, timeout: TimeInterval,
                        lineCallback: @escaping (String) -> Void) async throws -> CommandResult {
        let effectiveTimeout = timeout

        let cmdIdx = await ShellCommandRingBuffer.shared.didStart(command: command, sessionId: sid)

        let result: ISHCommandResult
        do {
            result = try await ISHExecutionCoordinator.shared.execute(
                sessionId: sid,
                command: command,
                timeout: effectiveTimeout,
                ownerId: sessionId,
                lineCallback: { line in
                    MainActor.assumeIsolated { lineCallback(line) }
                },
                pidCallback: { [weak self] pid in
                    Task { @MainActor in
                        self?.runningCommandPid = pid
                        self?.commandStartTime = pid > 0 ? Date() : nil
                    }
                }
            )
        } catch {
            await ShellCommandRingBuffer.shared.didAbort(index: cmdIdx)
            throw error
        }

        await ShellCommandRingBuffer.shared.didExit(index: cmdIdx, exitCode: result.exitCode)

        var output = Self.sanitizeTerminalOutput(result.output)

        if output.count > Self.kMaxToolResultChars {
            let totalChars = output.count
            let totalLines = output.components(separatedBy: "\n").count
            let halfLen = Self.kMaxToolResultChars / 2
            let head = String(output.prefix(halfLen))
            let tail = String(output.suffix(halfLen))
            output = head
                + "\n\n...\n\n"
                + tail
                + "\n\n[OUTPUT TRUNCATED] Showing first & last \(halfLen) of \(totalChars) chars (\(totalLines) lines total)."
                + "\nUse file_read tool to read specific sections."
        }

        return CommandResult(output: output, exitCode: result.exitCode)
    }

    /// Sanitize raw shell output so it matches what a user would actually see on a terminal.
    static func sanitizeTerminalOutput(_ raw: String) -> String {
        let crFolded: String
        if !raw.contains("\r") {
            crFolded = raw
        } else {
            var lines: [String] = []
            for chunk in raw.components(separatedBy: "\n") {
                if !chunk.contains("\r") {
                    lines.append(chunk)
                } else {
                    let segments = chunk.components(separatedBy: "\r")
                    let final = segments.last(where: { !$0.isEmpty }) ?? segments.last ?? ""
                    lines.append(final)
                }
            }
            var collapsed: [String] = []
            var blankRun = 0
            for line in lines {
                if line.isEmpty {
                    blankRun += 1
                    if blankRun <= 1 { collapsed.append(line) }
                } else {
                    blankRun = 0
                    collapsed.append(line)
                }
            }
            crFolded = collapsed.joined(separator: "\n")
        }

        guard crFolded.contains("\u{1B}") else { return crFolded }

        let pattern = "\u{1B}(?:\\[[0-9;]*[A-Za-z@`]|\\][^\u{07}\u{1B}]*(?:\u{07}|\u{1B}\\\\)|[@-Z\\\\-_]|\u{1B})"
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return crFolded }
        let range = NSRange(crFolded.startIndex..., in: crFolded)
        return regex.stringByReplacingMatches(in: crFolded, range: range, withTemplate: "")
    }

}
