import Foundation

// MARK: - File Mention (`@`) Menu

/// Diagnostic logger for the `@` file-mention picker.
private let mentionPickerLogger = AppLogger(category: "MentionPicker")

extension AIChatViewModel {

    /// Rows to render in the menu.
    var filteredMentionEntries: [FileMentionEntry] {
        let f = mentionFilter
        let result = FileMentionIndex.shared.matches(for: f)
        #if DEBUG
        let basenames = result.prefix(6).map { $0.basename }.joined(separator: ",")
        print("[MentionRead] filteredMentionEntries ACCESS filter=\"\(f)\" count=\(result.count) first6=[\(basenames)]")
        #endif
        return result
    }

    /// Called from `inputText.didSet` and `inputCaret.didSet`.
    func updateMentionMenuState() {
        if showSlashMenu {
            if showMentionMenu {
                mentionPickerLogger.info("[MentionPicker] event=dismiss reason=slashMenuOpen show=true→false")
                dismissMentionMenu()
            }
            return
        }
        let text = inputText
        let nsText = text as NSString
        let caret = max(0, min(inputCaret, nsText.length))

        var anchor = -1
        var idx = caret
        while idx > 0 {
            let prev = idx - 1
            let ch = nsText.character(at: prev)
            let scalar = UnicodeScalar(ch)
            if let s = scalar, CharacterSet.whitespacesAndNewlines.contains(s) { break }
            if ch == UInt16(UnicodeScalar("@").value) {
                if prev == 0 {
                    anchor = prev
                } else {
                    let before = nsText.character(at: prev - 1)
                    if let bs = UnicodeScalar(before), CharacterSet.whitespacesAndNewlines.contains(bs) {
                        anchor = prev
                    }
                }
                break
            }
            idx = prev
        }

        guard anchor >= 0 else {
            if showMentionMenu {
                let preview = String(inputText.prefix(60))
                mentionPickerLogger.info("[MentionPicker] event=dismiss reason=caretLeftAnchor inputLen=\(nsText.length) caretPos=\(caret) textPrefix=\"\(preview)\"")
                dismissMentionMenu()
            }
            return
        }
        let filterRange = NSRange(location: anchor + 1, length: caret - (anchor + 1))
        let filter = nsText.substring(with: filterRange)

        mentionAnchor = anchor
        mentionFilter = filter
        if !showMentionMenu {
            mentionSelectedIndex = 0
            let index = FileMentionIndex.shared
            let entriesCount = index.entries.count
            let isScanning = index.isScanning
            mentionPickerLogger.info("[MentionPicker] event=trigger anchor=\(anchor) caretPos=\(caret) filter=\"\(filter)\" entries=\(entriesCount) scanning=\(isScanning) sid=\(self.sessionId ?? "<nil>")")
            if !isScanning && !index.entries.isEmpty {
                showMentionMenu = true
                mentionPickerLogger.info("[MentionPicker] event=present mode=immediate entries=\(entriesCount)")
                index.refreshIfNeeded(sessionId: sessionId)
            } else {
                index.refreshIfNeeded(sessionId: sessionId)
                if index.isScanning {
                    mentionPickerLogger.info("[MentionPicker] event=present mode=deferred scanning=true awaiting scan-finish or 250ms grace")
                    let deferredAnchor = anchor
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        let waitStart = Date()
                        let scanFinish = Task<Void, Never> {
                            while FileMentionIndex.shared.isScanning {
                                try? await Task.sleep(nanoseconds: 30_000_000)
                                if Task.isCancelled { return }
                            }
                        }
                        let grace = Task<Void, Never> {
                            try? await Task.sleep(nanoseconds: 250_000_000)
                        }
                        _ = await withTaskGroup(of: Void.self) { group in
                            group.addTask { await scanFinish.value }
                            group.addTask { await grace.value }
                            await group.next()
                            group.cancelAll()
                        }
                        let waitMs = Int(Date().timeIntervalSince(waitStart) * 1000)
                        let stillScanning = FileMentionIndex.shared.isScanning
                        let nowEntries = FileMentionIndex.shared.entries.count
                        if self.mentionAnchor != deferredAnchor {
                            mentionPickerLogger.info("[MentionPicker] event=deferredAnchorDrift waitMs=\(waitMs) anchorChanged from=\(deferredAnchor) to=\(self.mentionAnchor) stillScanning=\(stillScanning) entries=\(nowEntries)")
                        }
                        self.showMentionMenu = true
                        mentionPickerLogger.info("[MentionPicker] event=presentDeferred waitMs=\(waitMs) stillScanning=\(stillScanning) entries=\(nowEntries)")
                    }
                } else {
                    showMentionMenu = true
                    mentionPickerLogger.info("[MentionPicker] event=present mode=eager-empty entries=\(entriesCount) scanning=false")
                }
            }
        } else {
            let count = filteredMentionEntries.count
            if count == 0 {
                mentionSelectedIndex = -1
            } else if mentionSelectedIndex < 0 || mentionSelectedIndex >= count {
                mentionSelectedIndex = 0
            }
        }
    }

    func dismissMentionMenu() {
        let wasShown = showMentionMenu
        showMentionMenu = false
        mentionSelectedIndex = -1
        mentionFilter = ""
        mentionAnchor = -1
        if wasShown {
            mentionPickerLogger.info("[MentionPicker] event=dismissed wasShown=true")
        }
    }

    func mentionMenuUp() {
        let count = filteredMentionEntries.count
        guard count > 0 else { return }
        if mentionSelectedIndex <= 0 {
            mentionSelectedIndex = count - 1
        } else {
            mentionSelectedIndex -= 1
        }
    }

    func mentionMenuDown() {
        let count = filteredMentionEntries.count
        guard count > 0 else { return }
        if mentionSelectedIndex >= count - 1 {
            mentionSelectedIndex = 0
        } else {
            mentionSelectedIndex += 1
        }
    }

    /// Commit the highlighted mention (or the first match) into the input.
    @discardableResult
    func executeSelectedMention() -> Bool {
        let entries = filteredMentionEntries
        guard !entries.isEmpty else { return false }
        let idx = (mentionSelectedIndex >= 0 && mentionSelectedIndex < entries.count)
            ? mentionSelectedIndex : 0
        selectMention(entries[idx])
        return true
    }

    /// Insert `entry.linuxPath` into the input, replacing the active `@<token>`.
    func selectMention(_ entry: FileMentionEntry) {
        guard mentionAnchor >= 0 else { return }
        let nsText = inputText as NSString
        let anchor = min(mentionAnchor, nsText.length)
        var endOffset = anchor + 1
        while endOffset < nsText.length {
            let ch = nsText.character(at: endOffset)
            if let s = UnicodeScalar(ch), CharacterSet.whitespacesAndNewlines.contains(s) { break }
            endOffset += 1
        }
        let replacement = "@\(entry.linuxPath) "
        let newText = nsText.replacingCharacters(
            in: NSRange(location: anchor, length: endOffset - anchor),
            with: replacement
        )
        let newCaret = anchor + (replacement as NSString).length
        mentionPickerLogger.info("[MentionPicker] event=select basename=\(entry.basename) pathLen=\((entry.linuxPath as NSString).length) candidatesAtSelect=\(self.filteredMentionEntries.count)")
        dismissMentionMenu()
        inputText = newText
        pendingCaret = newCaret
    }

}
