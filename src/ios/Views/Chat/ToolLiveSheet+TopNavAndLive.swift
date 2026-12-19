import Combine
import SwiftUI
import UIKit
import WebKit

extension ToolLiveSheet {
    // MARK: - Top nav bar: X + title + device icon

    var sheetNavBar: some View {
        VStack(spacing: 0) {
            HStack {
                Button { dismiss() } label: {
                    PsycheIconView(systemName: "xmark")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(ChatColors.primaryText)
                        .frame(width: 32, height: 32)
                        .background(ChatColors.secondaryBg)
                        .clipShape(Circle())
                }

                Spacer()

                // [T-step-timestamp v3 aa8b1128] Sheet nav bar reverted to a
                // single-line title. The HH:mm:ss · duration line was moved
                // out to the step pill's trailing column (under the
                // elapsed-duration "5s" text) so it lives next to where the
                // user is already scanning timing info.
                Text("Psyche Computer")
                    .font(.system(size: 15, weight: .semibold))

                Spacer()

                if isLive, onBrowserTakeover != nil, case .browserTool = block.kind {
                    Button {
                        onBrowserTakeover?()
                        activeSheet = .takeoverBrowser
                    } label: {
                        ZStack {
                            PsycheIconView(systemName: "hand.point.up.left", size: 13, fallbackWeight: .semibold)
                                .offset(x: -2, y: -1)
                            PsycheIconView(systemName: "globe")
                                .font(.system(size: 8, weight: .bold))
                                .offset(x: 5, y: 5)
                        }
                        .foregroundStyle(ChatColors.primaryText)
                        .frame(width: 32, height: 32)
                        .background(ChatColors.secondaryBg)
                        .clipShape(Circle())
                    }
                } else if case .browserTool = block.kind, browserPool != nil {
                    Button { activeSheet = .takeoverBrowser } label: {
                        toolIcon
                            .font(.system(size: 14))
                            .foregroundStyle(ChatColors.primaryText)
                            .frame(width: 32, height: 32)
                            .background(ChatColors.secondaryBg)
                            .clipShape(Circle())
                    }
                } else if case .fileWriteTool = block.kind {
                    Button {
                        let text = block.streamingFileContent
                            ?? extractWriteContent()
                            ?? block.content
                        UIPasteboard.general.string = text
                        navCopyDone = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { navCopyDone = false }
                    } label: {
                        PsycheIconView(systemName: navCopyDone ? "checkmark" : "doc.on.doc", size: 14)
                            .foregroundStyle(navCopyDone ? Color.green : ChatColors.primaryText)
                            .frame(width: 32, height: 32)
                            .background(ChatColors.secondaryBg)
                            .clipShape(Circle())
                    }
                } else if case .fileReadTool = block.kind {
                    Button {
                        UIPasteboard.general.string = block.content
                        navCopyDone = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { navCopyDone = false }
                    } label: {
                        PsycheIconView(systemName: navCopyDone ? "checkmark" : "doc.on.doc", size: 14)
                            .foregroundStyle(navCopyDone ? Color.green : ChatColors.primaryText)
                            .frame(width: 32, height: 32)
                            .background(ChatColors.secondaryBg)
                            .clipShape(Circle())
                    }
                } else if case .fileEditTool = block.kind {
                    Button {
                        let editStrings = extractEditStrings()
                        let text = editStrings.map { "OLD:\n\($0.oldString)\n\nNEW:\n\($0.newString)" } ?? block.content
                        UIPasteboard.general.string = text
                        navCopyDone = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { navCopyDone = false }
                    } label: {
                        PsycheIconView(systemName: navCopyDone ? "checkmark" : "doc.on.doc", size: 14)
                            .foregroundStyle(navCopyDone ? Color.green : ChatColors.primaryText)
                            .frame(width: 32, height: 32)
                            .background(ChatColors.secondaryBg)
                            .clipShape(Circle())
                    }
                } else if case .readImageTool = block.kind {
                    Button {
                        if let path = block.imageFilePath, let img = UIImage(contentsOfFile: path) {
                            UIPasteboard.general.image = img
                        }
                        navCopyDone = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { navCopyDone = false }
                    } label: {
                        PsycheIconView(systemName: navCopyDone ? "checkmark" : "doc.on.doc", size: 14)
                            .foregroundStyle(navCopyDone ? Color.green : ChatColors.primaryText)
                            .frame(width: 32, height: 32)
                            .background(ChatColors.secondaryBg)
                            .clipShape(Circle())
                    }
                } else if case .memoryTool = block.kind {
                    Button {
                        let text = memoryWriteContentFromArgs() ?? block.content
                        UIPasteboard.general.string = text
                        navCopyDone = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { navCopyDone = false }
                    } label: {
                        PsycheIconView(systemName: navCopyDone ? "checkmark" : "doc.on.doc", size: 14)
                            .foregroundStyle(navCopyDone ? Color.green : ChatColors.primaryText)
                            .frame(width: 32, height: 32)
                            .background(ChatColors.secondaryBg)
                            .clipShape(Circle())
                    }
                } else if case .delegateTool = block.kind {
                    // [T-sub-agents-resume] Only for a run the app lost when it
                    // was killed. A finished / cancelled / timed-out agent is
                    // not offered this: those ended by decision, and a button
                    // inviting the user around that decision would be wrong.
                    if isInterruptedAgent(block) {
                        Button {
                            let childId = block.helperChildSessionId
                                ?? (AIChatViewModel.parseDelegateResult(block.content)?["child_session_id"] as? String)
                            guard let childId, let sid = sessionId,
                                  let parent = ViewModelCache.shared.get(for: sid) else { return }
                            AppLogger(category: "ToolLiveSheet").info("[agent] resume tapped child=\(childId.prefix(8))")
                            dismiss()
                            Task { @MainActor in
                                if let why = await parent.resumeInterruptedHelper(childSessionId: childId) {
                                    AppLogger(category: "ToolLiveSheet").warning("[agent] resume refused — \(why)")
                                }
                            }
                        } label: {
                            PsycheIconView(systemName: "arrow.clockwise")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(HelperAccent.color)
                                .frame(width: 32, height: 32)
                                .background(ChatColors.secondaryBg)
                                .clipShape(Circle())
                        }
                        .accessibilityLabel(Text("Resume sub agent", comment: "VoiceOver label for the button that restarts an interrupted sub agent"))
                    }
                    // [T-agent-detail-buttons] An agent block has no shell
                    // command to prefill; its top-right action is the child's
                    // live conversation, behind a chat-bubble glyph.
                    Button {
                        // [T-subagent-link-survives-reload] Last resort: the live
                        // job that this block started, by tool_use id.
                        let childId = block.helperChildSessionId
                            ?? (AIChatViewModel.parseDelegateResult(block.content)?["child_session_id"] as? String)
                            ?? block.toolUseId.flatMap { AgentJobRegistry.shared.childSessionId(forToolUseId: $0) }
                        AppLogger(category: "ToolLiveSheet").info("[agent] transcript button tapped child=\(childId?.prefix(8) ?? "nil") linked=\(block.helperChildSessionId != nil) tool=\(block.toolUseId?.prefix(12) ?? "nil")")
                        guard let childId else {
                            AppLogger(category: "ToolLiveSheet").warning("[agent] transcript button: no child session for tool=\(block.toolUseId?.prefix(12) ?? "nil") — nothing to open")
                            return
                        }
                        // [T-agent-transcript-halfsheet] Stack the transcript ON
                        // TOP of this tool sheet, so closing it returns here.
                        //
                        // This used to dismiss this sheet and have the chat page
                        // present a full-screen cover, which is exactly what
                        // users hit: going "back" landed on the chat, not on the
                        // tool sheet they had opened it from.
                        //
                        // The earlier nested attempt failed because the cover was
                        // attached to a view inside the per-block content, which
                        // is torn down whenever a running agent's block
                        // re-renders. `activeSheet` is ToolLiveSheet's own
                        // root-level @State and its `.sheet(item:)` sits on the
                        // root of the body, so a block re-render cannot reach it.
                        let title = block.toolSummary ?? block.toolDescription
                        activeSheet = .agentTranscript(HelperSheetTarget(id: childId, title: title))
                    } label: {
                        PsycheIconView(.textBubble, size: 15)
                            .foregroundStyle(ChatColors.primaryText)
                            .frame(width: 32, height: 32)
                            .background(ChatColors.secondaryBg)
                            .clipShape(Circle())
                    }
                    .accessibilityLabel(AppLocalized("Open live agent conversation"))
                    .accessibilityIdentifier("agentTranscriptButton")
                } else {
                    Button { showTerminal = true } label: {
                        toolIcon
                            .font(.system(size: 14))
                            .foregroundStyle(ChatColors.primaryText)
                            .frame(width: 32, height: 32)
                            .background(ChatColors.secondaryBg)
                            .clipShape(Circle())
                    }
                }
            }

        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Color(UIColor.systemBackground))
        .fullScreenCover(isPresented: $showTerminal) {
            NavigationStack {
                // Pre-fill the shell command the tool is currently running,
                // WITHOUT a trailing newline — the user can review/edit and
                // press Enter themselves (intentional, not auto-run).
                ISHTerminalView(
                    sessionId: sessionId,
                    showCloseButton: true,
                    initCommand: terminalPrefillCommand
                )
            }
            .preferredColorScheme(.dark)
        }
        // [T-applock-cover-bypass] A tool sheet is a child presentation of the
        // chat page, so the app lock's dismiss-all must reach this cover too;
        // otherwise the terminal stays live above the lock screen.
        .modifier(DismissImmersiveCoversListener {
            if showTerminal { showTerminal = false }
        })
    }

    /// Command to pre-fill in the terminal when the top-right terminal button
    /// is tapped. Only shell_execute tools carry a runnable command; all other
    /// tool kinds fall through to no pre-fill so the terminal just opens on a
    /// fresh prompt.
    private var terminalPrefillCommand: String? {
        if case .shellTool(let cmd) = block.kind, !cmd.isEmpty {
            return cmd
        }
        return nil
    }

    /// Tool name + truncated parameters for the nav bar subtitle.
    private var navToolDetail: String {
        switch block.kind {
        case .text, .thinking:
            return ""
        case .shellTool(let cmd):
            return "shell_execute(\(truncateParam(cmd)))"
        case .fileReadTool(let path):
            return "file_read(\(truncateParam(path)))"
        case .fileWriteTool(let path):
            return "file_write(\(truncateParam(path)))"
        case .fileEditTool(let path):
            return "file_edit(\(truncateParam(path)))"
        case .browserTool(let action):
            return "browser_use(\(truncateParam(action)))"
        case .readImageTool(let path):
            return "read_image(\(truncateParam(path)))"
        case .memoryTool(let action):
            return "\(truncateParam(action))"
        case .userAskTool:
            return "user_ask"
        case .delegateTool(let title):
            return "delegate_task(\(truncateParam(title)))"
        case .info:
            return ""
        }
    }

    private func truncateParam(_ s: String) -> String {
        s.count > 100 ? String(s.prefix(100)) + "..." : s
    }

    @ViewBuilder
    private var toolIcon: some View {
        switch block.kind {
        case .shellTool: PsycheIconView(systemName: "terminal")
        case .fileReadTool: PsycheIconView(systemName: "doc.text")
        case .fileWriteTool: PsycheIconView(systemName: "doc.text.fill")
        case .fileEditTool: PsycheIconView(systemName: "square.and.pencil")
        case .browserTool: PsycheIconView(systemName: "globe")
        case .readImageTool: PsycheIconView(systemName: "photo")
        case .memoryTool: PsycheIconView(systemName: "brain.head.profile")
        case .delegateTool: PsycheIconView(systemName: HelperAccent.icon)
        case .userAskTool: PsycheIconView(systemName: "questionmark.bubble")
        case .info: PsycheIconView(systemName: "arrow.triangle.2.circlepath")
        case .text: PsycheIconView(systemName: "text.alignleft")
        case .thinking: PsycheIconView(.thinking)
        }
    }

    // MARK: - Live content area

    @ViewBuilder
    var liveContent: some View {
        if case .userAskTool = block.kind {
            // [T-user-ask-thumbnail] The same digest as the tile, never the
            // raw stream placeholder or the result JSON.
            UserAskSummaryView(block: block, compact: false)
        } else if isLive {
            // Currently executing — show live content
            switch block.kind {
            case .browserTool: browserContent
            case .fileWriteTool:
                let liveText = block.streamingFileContent.flatMap { $0.isEmpty ? nil : $0 } ?? block.content
                fileEditorContent(liveText, isStreaming: true)
            case .fileEditTool:
                fileDiffContent(isStreaming: true)
            case .fileReadTool: fileEditorContent(block.content)
            case .readImageTool:
                // [T-readimage-fail-visible] Same card as the completed view,
                // so "reading…" and a failure reason sit in a framed card.
                if let img = block.imageFilePath.flatMap({ UIImage(contentsOfFile: $0) }) {
                    browserResultContent(image: img, text: block.content)
                } else {
                    readImageResultContent(block.content)
                }
            case .memoryTool:
                let content = memoryWriteContentFromArgs() ?? block.content
                memoryEditorContent(content, action: memoryActionName(), isStreaming: true)
            case .delegateTool:
                HelperDetailCard(block: block)
            default: textContent
            }
        } else if case .delegateTool = block.kind {
            // A helper's persisted snapshot is the result JSON — never show it raw.
            HelperDetailCard(block: block)
        } else if let snap = currentSnapshot {
            // Completed with a persisted snapshot — render it
            snapshotContent(snap)
        } else {
            // Fallback to block content
            switch block.kind {
            case .browserTool:
                if let img = block.imageFilePath.flatMap({ UIImage(contentsOfFile: $0) }) {
                    browserResultContent(image: img, text: block.content)
                } else {
                    browserTextResultContent(block.content)
                }
            case .readImageTool:
                if let img = block.imageFilePath.flatMap({ UIImage(contentsOfFile: $0) }) {
                    browserResultContent(image: img, text: block.content)
                } else {
                    readImageResultContent(block.content)
                }
            case .fileEditTool:
                fileDiffContent()
            case .fileWriteTool(let path), .fileReadTool(let path):
                // Try reading actual file content from disk
                let hostURL = RootfsManager.shared.dataPath.appendingPathComponent(String(path.dropFirst()))
                let diskContent = (try? String(contentsOf: hostURL, encoding: .utf8)) ?? ""
                if !diskContent.isEmpty {
                    fileEditorContent(diskContent, toolResult: block.content)
                } else {
                    fileEditorContent(block.content)
                }
            case .memoryTool:
                let content = memoryWriteContentFromArgs() ?? block.content
                memoryEditorContent(content, action: memoryActionName(), resultText: block.content)
            case .delegateTool:
                HelperDetailCard(block: block)
            default:
                textContent
            }
        }
    }

    /// Render a persisted snapshot (image or text).
    @ViewBuilder
    private func snapshotContent(_ item: ToolSnapshotItem) -> some View {
        switch item.snapshot.type {
        case .image:
            if let ref = item.snapshot.mediaRef {
                let url = item.mediaResolver(ref)
                if let img = UIImage(contentsOfFile: url.path) {
                    browserResultContent(image: img, text: block.content)
                } else {
                    textContent
                }
            } else {
                textContent
            }
        case .text:
            if case .fileWriteTool = block.kind, let text = item.snapshot.text, !text.isEmpty {
                fileEditorContent(text, toolResult: block.content)
            } else if case .fileEditTool = block.kind {
                fileDiffContent()
            } else if case .fileReadTool = block.kind, let text = item.snapshot.text, !text.isEmpty {
                fileEditorContent(text)
            } else if case .memoryTool = block.kind {
                let content = memoryWriteContentFromArgs() ?? item.snapshot.text ?? block.content
                memoryEditorContent(content, action: memoryActionName(), resultText: block.content)
            } else if case .browserTool = block.kind, let text = item.snapshot.text, !text.isEmpty {
                browserTextResultContent(text)
            } else if case .readImageTool = block.kind {
                readImageResultContent(item.snapshot.text.flatMap { $0.isEmpty ? nil : $0 } ?? block.content)
            } else if let text = item.snapshot.text, !text.isEmpty {
                snapshotTextContent(text)
            } else {
                textContent
            }
        }
    }

    /// Combined browser result: action capsules + screenshot image + result text card.
    func browserResultContent(image: UIImage, text: String) -> some View {
        let action: String = {
            if case .browserTool(let a) = block.kind { return a }
            return ""
        }()
        let url: String = resolvedBrowserURL
        let script: String? = browserScriptFromArgs()

        return ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                // Action + URL capsules
                if !action.isEmpty || !url.isEmpty {
                    HStack(spacing: 8) {
                        if !action.isEmpty {
                            Text(action)
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(PsycheColors.interactivePrimaryLabel)
                                .psycheGoldOutline()
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background { PsycheCreamSurface(shape: Capsule()) }
                        }
                        if !url.isEmpty {
                            CopyableURLCapsule(url: url)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.top, 12)
                }

                // JS script card for execute_js
                if let script {
                    jsScriptCard(script)
                }

                // Screenshot — shadowed card matching read_image style.
                // Use .scaledToFit + frame(maxWidth:.infinity) so the image
                // shrinks to the container width regardless of its intrinsic
                // pixel size; previously a GeometryReader-based explicit
                // .frame(width:height:) sometimes ended up applying a
                // proposed-size that was larger than the visible viewport,
                // leaving the right edge clipped.
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: .infinity)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10)
                        .stroke(Color(UIColor.separator).opacity(0.5), lineWidth: 0.5))
                    .shadow(color: .black.opacity(0.18), radius: 8, x: 0, y: 3)
                    .contextMenu {
                        Button { UIPasteboard.general.image = image } label: {
                            PsycheLabel("Copy Image", icon: .copy)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.top, action.isEmpty && url.isEmpty ? 12 : 0)

                    // Result text — file editor style card
                    if !text.isEmpty {
                        VStack(spacing: 0) {
                            // Title bar
                            HStack(spacing: 6) {
                                PsycheIconView(systemName: "globe")
                                    .font(.system(size: 12))
                                    .foregroundStyle(Color(UIColor.secondaryLabel))
                                Text("Result")
                                    .font(.system(size: 13, weight: .medium))
                                    .foregroundStyle(Color(UIColor.label))
                                    .lineLimit(1)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .background(Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 0.13, alpha: 1) : UIColor(white: 0.92, alpha: 1) }))

                            Divider()

                            // Result content — chunked + windowed, and now
                            // sanitized: this path used to feed raw text
                            // (ANSI codes, unbounded line length) straight
                            // into CoreText.
                            VStack(alignment: .leading, spacing: 0) {
                                LazyRevealChunks(chunks: Self.chunkedLines(text), resetKey: block.id) { t in
                                    Text(t)
                                        .font(.system(size: 13, design: .monospaced))
                                        .foregroundStyle(Color(UIColor.label))
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .padding(.horizontal, 14)
                                }
                            }
                            .textSelection(.enabled)
                            .padding(.vertical, 14)
                        }
                        .background(Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 0.10, alpha: 1) : UIColor(white: 0.94, alpha: 1) }))
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 0.25, alpha: 1) : UIColor(white: 0.82, alpha: 1) }), lineWidth: 0.5))
                        .padding(.horizontal, 12)
                    }
            }
            .padding(.bottom, 16)
        }
    }

    /// Browser text-only result: action + URL capsules + file-editor-style result card.
    private func browserTextResultContent(_ text: String) -> some View {
        let action: String = {
            if case .browserTool(let a) = block.kind { return a }
            return ""
        }()
        let url: String = resolvedBrowserURL
        let script: String? = browserScriptFromArgs()

        return ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                // Action + URL capsules
                if !action.isEmpty || !url.isEmpty {
                    HStack(spacing: 8) {
                        if !action.isEmpty {
                            Text(action)
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(PsycheColors.interactivePrimaryLabel)
                                .psycheGoldOutline()
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background { PsycheCreamSurface(shape: Capsule()) }
                        }
                        if !url.isEmpty {
                            CopyableURLCapsule(url: url)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.top, 12)
                }

                // JS script card for execute_js
                if let script {
                    jsScriptCard(script)
                }

                // Result text — file editor style card
                if !text.isEmpty {
                    VStack(spacing: 0) {
                        // Title bar
                        HStack(spacing: 6) {
                            PsycheIconView(systemName: "globe")
                                .font(.system(size: 12))
                                .foregroundStyle(Color(UIColor.secondaryLabel))
                            Text("Result")
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(Color(UIColor.label))
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 0.13, alpha: 1) : UIColor(white: 0.92, alpha: 1) }))

                        Divider()

                        // Result content — chunked + windowed (was one Text
                        // holding the whole result).
                        VStack(alignment: .leading, spacing: 0) {
                            LazyRevealChunks(chunks: Self.chunkedLines(text), resetKey: block.id) { t in
                                Text(t)
                                    .font(.system(size: 13, design: .monospaced))
                                    .foregroundStyle(Color(UIColor.label))
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.horizontal, 14)
                            }
                        }
                        .textSelection(.enabled)
                        .padding(.vertical, 14)
                    }
                    .background(Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 0.10, alpha: 1) : UIColor(white: 0.94, alpha: 1) }))
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 0.25, alpha: 1) : UIColor(white: 0.82, alpha: 1) }), lineWidth: 0.5))
                    .padding(.horizontal, 12)
                }
            }
            .padding(.bottom, 16)
        }
    }

    /// Zoomable image: fits width, supports pinch-to-zoom and drag.
    private func zoomableImage(_ img: UIImage) -> some View {
        ZoomableImageView(image: img)
    }

    /// Rendered snapshot text (last N lines of tool output).
    func snapshotTextContent(_ text: String) -> some View {
        GeometryReader { geo in
            let cardWidth = geo.size.width - 24 // 12pt horizontal padding each side
            let cardMinHeight = cardWidth * 3.0 / 4.0
            Group {
                if case .shellTool(let cmd) = block.kind {
                    // Shell: command header + chunked output. Chunking avoids the
                    // SwiftUI `Text` soft-truncation ceiling on long output.
                    let cmdPrefix = "$ \(cmd)\n"
                    let output = text.hasPrefix(cmdPrefix) ? String(text.dropFirst(cmdPrefix.count)) : text
                    let chunks = Self.chunkedLines(output.isEmpty ? " " : output)
                    ScrollView {
                        VStack(alignment: .leading, spacing: 0) {
                            Text("$ \(cmd)")
                                .font(.system(size: 13, weight: .bold, design: .monospaced))
                                .foregroundColor(.white)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 14)
                                .padding(.top, 14)

                            LazyRevealChunks(chunks: chunks, resetKey: block.id) { text in
                                Text(attributedShellLine(text))
                                    .font(.system(size: 13, design: .monospaced))
                                    .foregroundColor(accentColor)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.horizontal, 14)
                            }
                        }
                        .textSelection(.enabled)
                        .padding(.bottom, 14)
                        .frame(maxWidth: .infinity, minHeight: cardMinHeight, alignment: .topLeading)
                        .background(Color.black)
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 0.25, alpha: 1) : UIColor(white: 0.82, alpha: 1) }), lineWidth: 0.5))
                        .padding(.horizontal, 12)
                        .padding(.top, 12)
                        .padding(.bottom, 16)
                    }
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 0) {
                            if !contentHeader.isEmpty {
                                Text(contentHeader)
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(ChatColors.secondaryText)
                                    .padding(.horizontal, 16)
                                    .padding(.top, 16)
                                    .padding(.bottom, 8)
                                    .frame(maxWidth: .infinity, alignment: .center)
                            }

                            // [T-ios-tool-sheet-watchdog] Chunked + windowed:
                            // this generic snapshot path is where any tool
                            // without a dedicated renderer lands, so a 50KB
                            // subagent result used to be one giant Text.
                            VStack(alignment: .leading, spacing: 0) {
                                LazyRevealChunks(chunks: Self.chunkedLines(text.isEmpty ? " " : text), resetKey: block.id) { t in
                                    Text(t)
                                        .font(.system(size: 13, design: .monospaced))
                                        .foregroundStyle(accentColor)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .padding(.horizontal, 14)
                                }
                            }
                            .frame(maxWidth: .infinity, minHeight: cardMinHeight, alignment: .topLeading)
                            .textSelection(.enabled)
                            .padding(.vertical, 14)
                            .background(Color(white: 0.12))
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                            .padding(.horizontal, 12)
                        }
                        .padding(.bottom, 16)
                    }
                }
            }
        }
    }

    /// Minimal info stub for file_read in snapshot view — avoids duplicating content already shown in chat.
    private func fileReadInfoView(fileName: String, charCount: Int) -> some View {
        HStack(spacing: 6) {
            PsycheIconView(systemName: "doc.text")
                .font(.system(size: 12))
                .foregroundStyle(Color(UIColor.secondaryLabel))
            Text(fileName)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Color(UIColor.label))
                .lineLimit(1)
            Text("(\(Self.formatCharCount(charCount)))")
                .font(.system(size: 11))
                .foregroundStyle(Color(UIColor.tertiaryLabel))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    /// Editor-style preview for file_read / file_write tool results.
    /// - Parameter fileContent: The actual file content to display in the editor.
    /// - Parameter toolResult: Optional tool result info (psyche_url etc.) shown below the editor.
}
