//
//  TerminalInputView.swift
//  Psyche
//

import SwiftUI
import UIKit

/// Invisible UIView that captures keyboard input and forwards to the terminal.
struct TerminalInputView: UIViewRepresentable {
    /// Called with raw bytes to send to the TTY.
    var onInput: (Data) -> Void

    /// Whether application cursor key mode is active.
    var applicationCursorKeys: Bool

    /// Whether the keyboard should be visible.
    @Binding var isActive: Bool

    /// Whether Ctrl modifier is sticky (from accessory bar).
    @Binding var ctrlActive: Bool

    /// Whether the terminal view is currently visible (not obscured by sheet).
    var isTerminalVisible: Bool = true

    func makeUIView(context: Context) -> TerminalKeyInputView {
        let view = TerminalKeyInputView()
        view.onInput = onInput
        view.applicationCursorKeys = applicationCursorKeys
        view.ctrlActive = ctrlActive
        view.onCtrlConsumed = { ctrlActive = false }
        view.inputAssistantItem.leadingBarButtonGroups = []
        view.inputAssistantItem.trailingBarButtonGroups = []
        context.coordinator.view = view
        return view
    }

    func updateUIView(_ uiView: TerminalKeyInputView, context: Context) {
        uiView.onInput = onInput
        uiView.applicationCursorKeys = applicationCursorKeys
        uiView.ctrlActive = ctrlActive

        let shouldBeFirstResponder = isActive && isTerminalVisible
        let coord = context.coordinator
        let shouldBeChanged = coord.lastShouldBeFirstResponder != shouldBeFirstResponder
        coord.lastShouldBeFirstResponder = shouldBeFirstResponder

        guard shouldBeChanged else { return }
        if shouldBeFirstResponder, !uiView.isFirstResponder {
            DispatchQueue.main.async { uiView.becomeFirstResponder() }
        } else if !shouldBeFirstResponder, uiView.isFirstResponder {
            DispatchQueue.main.async { uiView.resignFirstResponder() }
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    class Coordinator {
        weak var view: TerminalKeyInputView?
        var lastShouldBeFirstResponder: Bool = false
    }
}

// MARK: - UITextInput View

/// Custom UIView implementing UITextInput for terminal input with IME support.
class TerminalKeyInputView: UIView, UITextInput {
    var onInput: ((Data) -> Void)?
    var applicationCursorKeys: Bool = false
    var ctrlActive: Bool = false
    var onCtrlConsumed: (() -> Void)?

    // MARK: - Marked text state (IME composition)

    /// Text currently being composed by IME (e.g. pinyin → Chinese).
    private var _markedText: String?
    private var _markedRange: NSRange = NSRange(location: NSNotFound, length: 0)
    private var _selectedRange: NSRange = NSRange(location: 0, length: 0)

    // MARK: - UIKeyInput

    var hasText: Bool { true }

    func insertText(_ text: String) {
        let t0 = TerminalRedrawLog.nowMs()
        if TerminalRedrawLog.pendingInputAt == nil {
            TerminalRedrawLog.pendingInputAt = t0
            TerminalRedrawLog.pendingInputChar = text.replacingOccurrences(of: "\n", with: "\\n")
        }

        _markedText = nil
        _markedRange = NSRange(location: NSNotFound, length: 0)

        if ctrlActive {
            if let firstChar = text.lowercased().first,
               let ascii = firstChar.asciiValue,
               ascii >= Character("a").asciiValue!,
               ascii <= Character("z").asciiValue! {
                let controlCode = ascii - Character("a").asciiValue! + 1
                sendBytes([controlCode])
                onCtrlConsumed?()
                TerminalRedrawLog.log(String(format: "insertText ctrl='%@' dispatch=%.1fms", text, TerminalRedrawLog.nowMs() - t0))
                return
            }
            onCtrlConsumed?()
        }

        if let data = text.data(using: .utf8) {
            onInput?(data)
        }
        TerminalRedrawLog.log(String(format: "insertText '%@' bytes=%d dispatch=%.1fms",
            text.replacingOccurrences(of: "\n", with: "\\n"),
            text.utf8.count,
            TerminalRedrawLog.nowMs() - t0))
    }

    func deleteBackward() {
        if _markedText != nil {
            _markedText = nil
            _markedRange = NSRange(location: NSNotFound, length: 0)
            return
        }
        sendBytes([0x7F])
    }

    // MARK: - UITextInput: Marked Text (IME composition)

    func setMarkedText(_ markedText: String?, selectedRange: NSRange) {
        _markedText = markedText
        if let text = markedText, !text.isEmpty {
            _markedRange = NSRange(location: 0, length: text.count)
        } else {
            _markedRange = NSRange(location: NSNotFound, length: 0)
        }
        _selectedRange = selectedRange
    }

    func unmarkText() {
        if let text = _markedText, !text.isEmpty,
           let data = text.data(using: .utf8) {
            onInput?(data)
        }
        _markedText = nil
        _markedRange = NSRange(location: NSNotFound, length: 0)
    }

    var markedTextRange: UITextRange? {
        guard _markedText != nil, _markedRange.location != NSNotFound else { return nil }
        return TerminalTextRange(range: _markedRange)
    }

    var markedTextStyle: [NSAttributedString.Key: Any]? {
        get { nil }
        set { /* ignored */ }
    }

    // MARK: - UITextInput: Selection

    var selectedTextRange: UITextRange? {
        get { TerminalTextRange(range: _selectedRange) }
        set { /* Terminal doesn't need text selection on the input view */ }
    }

    // MARK: - UITextInput: Text manipulation (minimal stubs for protocol conformance)

    func text(in range: UITextRange) -> String? {
        return _markedText
    }

    func replace(_ range: UITextRange, withText text: String) {
        if let data = text.data(using: .utf8) {
            onInput?(data)
        }
    }

    var beginningOfDocument: UITextPosition {
        TerminalTextPosition(offset: 0)
    }

    var endOfDocument: UITextPosition {
        TerminalTextPosition(offset: _markedText?.count ?? 0)
    }

    func textRange(from fromPosition: UITextPosition, to toPosition: UITextPosition) -> UITextRange? {
        guard let from = fromPosition as? TerminalTextPosition,
              let to = toPosition as? TerminalTextPosition else { return nil }
        let range = NSRange(location: from.offset, length: to.offset - from.offset)
        return TerminalTextRange(range: range)
    }

    func position(from position: UITextPosition, offset: Int) -> UITextPosition? {
        guard let pos = position as? TerminalTextPosition else { return nil }
        let newOffset = pos.offset + offset
        guard newOffset >= 0 else { return nil }
        return TerminalTextPosition(offset: newOffset)
    }

    func position(from position: UITextPosition, in direction: UITextLayoutDirection, offset: Int) -> UITextPosition? {
        return self.position(from: position, offset: direction == .right || direction == .down ? offset : -offset)
    }

    func compare(_ position: UITextPosition, to other: UITextPosition) -> ComparisonResult {
        guard let a = position as? TerminalTextPosition,
              let b = other as? TerminalTextPosition else { return .orderedSame }
        if a.offset < b.offset { return .orderedAscending }
        if a.offset > b.offset { return .orderedDescending }
        return .orderedSame
    }

    func offset(from: UITextPosition, to toPosition: UITextPosition) -> Int {
        guard let a = from as? TerminalTextPosition,
              let b = toPosition as? TerminalTextPosition else { return 0 }
        return b.offset - a.offset
    }

    // MARK: - UITextInput: Layout (stubs — invisible view has no layout)

    var inputDelegate: (any UITextInputDelegate)? {
        get { _inputDelegate }
        set { _inputDelegate = newValue }
    }
    private weak var _inputDelegate: (any UITextInputDelegate)?

    lazy var tokenizer: any UITextInputTokenizer = UITextInputStringTokenizer(textInput: self)

    func position(within range: UITextRange, farthestIn direction: UITextLayoutDirection) -> UITextPosition? {
        guard let r = range as? TerminalTextRange else { return nil }
        return direction == .right || direction == .down
            ? TerminalTextPosition(offset: r.range.upperBound)
            : TerminalTextPosition(offset: r.range.location)
    }

    func characterRange(byExtending position: UITextPosition, in direction: UITextLayoutDirection) -> UITextRange? {
        return nil
    }

    func baseWritingDirection(for position: UITextPosition, in direction: UITextStorageDirection) -> NSWritingDirection {
        .leftToRight
    }

    func setBaseWritingDirection(_ writingDirection: NSWritingDirection, for range: UITextRange) {}

    func firstRect(for range: UITextRange) -> CGRect { .zero }
    func caretRect(for position: UITextPosition) -> CGRect { .zero }

    func selectionRects(for range: UITextRange) -> [UITextSelectionRect] { [] }

    func closestPosition(to point: CGPoint) -> UITextPosition? { nil }
    func closestPosition(to point: CGPoint, within range: UITextRange) -> UITextPosition? { nil }
    func characterRange(at point: CGPoint) -> UITextRange? { nil }

    // MARK: - UIResponder

    override var canBecomeFirstResponder: Bool { true }

    // MARK: - UITextInputTraits

    var keyboardAppearance: UIKeyboardAppearance = .dark
    var autocorrectionType: UITextAutocorrectionType = .no
    var autocapitalizationType: UITextAutocapitalizationType = .none
    var smartQuotesType: UITextSmartQuotesType = .no
    var smartDashesType: UITextSmartDashesType = .no
    var smartInsertDeleteType: UITextSmartInsertDeleteType = .no
    var spellCheckingType: UITextSpellCheckingType = .no
    var keyboardType: UIKeyboardType = .default

    // MARK: - Key Commands
    override var keyCommands: [UIKeyCommand]? {
        var commands: [UIKeyCommand] = []
        for c in "abcdefghijklmnopqrstuvwxyz" {
            let ctrl = UIKeyCommand(input: String(c), modifierFlags: .control, action: #selector(handleCtrlKey(_:)))
            ctrl.wantsPriorityOverSystemBehavior = true
            commands.append(ctrl)

            let alt = UIKeyCommand(input: String(c), modifierFlags: .alternate, action: #selector(handleAltKey(_:)))
            alt.wantsPriorityOverSystemBehavior = true
            commands.append(alt)
        }
        for ch in "0123456789-=[]\\;',./`" {
            let cmd = UIKeyCommand(input: String(ch), modifierFlags: .alternate, action: #selector(handleAltKey(_:)))
            cmd.wantsPriorityOverSystemBehavior = true
            commands.append(cmd)
        }
        return commands
    }

    /// [Psyche#277] Kept as a second path for Ctrl+letter (see `pressesBegan`).
    @objc private func handleCtrlKey(_ command: UIKeyCommand) {
        guard let input = command.input?.lowercased(),
              let code = TerminalControlKeyMapper.controlCode(for: input) else { return }
        emitControlCode(code, fromPress: false)
    }

    @objc private func handleAltKey(_ command: UIKeyCommand) {
        guard let input = command.input,
              let data = input.data(using: .utf8) else { return }
        var bytes: [UInt8] = [0x1B]
        bytes.append(contentsOf: data)
        sendBytes(bytes)
    }

    // MARK: - Physical Key Presses

    /// Presses consumed in `pressesBegan`.
    private var consumedPresses: Set<ObjectIdentifier> = []

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        var handled = false

        for press in presses {
            guard let key = press.key else { continue }

            switch key.keyCode {
            case .keyboardUpArrow:
                sendModifiedArrow(0x41, key.modifierFlags)
                handled = true
            case .keyboardDownArrow:
                sendModifiedArrow(0x42, key.modifierFlags)
                handled = true
            case .keyboardRightArrow:
                sendModifiedArrow(0x43, key.modifierFlags)
                handled = true
            case .keyboardLeftArrow:
                sendModifiedArrow(0x44, key.modifierFlags)
                handled = true
            case .keyboardEscape:
                sendBytes([0x1B])
                handled = true
            case .keyboardTab:
                sendBytes([0x09])
                handled = true
            case .keyboardHome:
                sendBytes([0x1B, 0x5B, 0x48])
                handled = true
            case .keyboardEnd:
                sendBytes([0x1B, 0x5B, 0x46])
                handled = true
            case .keyboardPageUp:
                sendBytes([0x1B, 0x5B, 0x35, 0x7E])
                handled = true
            case .keyboardPageDown:
                sendBytes([0x1B, 0x5B, 0x36, 0x7E])
                handled = true
            case .keyboardDeleteForward:
                sendBytes([0x1B, 0x5B, 0x33, 0x7E])
                handled = true
            case .keyboardF1:
                sendBytes([0x1B, 0x4F, 0x50])
                handled = true
            case .keyboardF2:
                sendBytes([0x1B, 0x4F, 0x51])
                handled = true
            case .keyboardF3:
                sendBytes([0x1B, 0x4F, 0x52])
                handled = true
            case .keyboardF4:
                sendBytes([0x1B, 0x4F, 0x53])
                handled = true
            case .keyboardF5:
                sendBytes([0x1B, 0x5B, 0x31, 0x35, 0x7E])
                handled = true
            case .keyboardF6:
                sendBytes([0x1B, 0x5B, 0x31, 0x37, 0x7E])
                handled = true
            case .keyboardF7:
                sendBytes([0x1B, 0x5B, 0x31, 0x38, 0x7E])
                handled = true
            case .keyboardF8:
                sendBytes([0x1B, 0x5B, 0x31, 0x39, 0x7E])
                handled = true
            case .keyboardF9:
                sendBytes([0x1B, 0x5B, 0x32, 0x30, 0x7E])
                handled = true
            case .keyboardF10:
                sendBytes([0x1B, 0x5B, 0x32, 0x31, 0x7E])
                handled = true
            case .keyboardF11:
                sendBytes([0x1B, 0x5B, 0x32, 0x33, 0x7E])
                handled = true
            case .keyboardF12:
                sendBytes([0x1B, 0x5B, 0x32, 0x34, 0x7E])
                handled = true
            default:
                let flags = key.modifierFlags
                guard flags.contains(.control), !flags.contains(.command),
                      let code = TerminalControlKeyMapper.controlCode(for: key.charactersIgnoringModifiers)
                else { break }
                if flags.contains(.alternate) {
                    sendBytes([0x1B, code])
                    lastControlEmit = (code, true, CACurrentMediaTime())
                } else {
                    emitControlCode(code, fromPress: true)
                }
                handled = true
            }
            if handled { consumedPresses.insert(ObjectIdentifier(press)) }
        }

        if !handled {
            super.pressesBegan(presses, with: event)
        }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let passthrough = presses.filter { consumedPresses.remove(ObjectIdentifier($0)) == nil }
        if !passthrough.isEmpty { super.pressesEnded(passthrough, with: event) }
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let passthrough = presses.filter { consumedPresses.remove(ObjectIdentifier($0)) == nil }
        if !passthrough.isEmpty { super.pressesCancelled(passthrough, with: event) }
    }

    /// Last control code sent, which path sent it, and when.
    private var lastControlEmit: (code: UInt8, fromPress: Bool, at: CFTimeInterval)?

    /// [Psyche#277] Single exit for hardware Ctrl+key from both paths.
    private func emitControlCode(_ code: UInt8, fromPress: Bool) {
        let now = CACurrentMediaTime()
        if let last = lastControlEmit, last.code == code, last.fromPress != fromPress,
           now - last.at < 0.05 {
            return
        }
        lastControlEmit = (code, fromPress, now)
        sendBytes([code])
    }

    // MARK: - Helpers

    private func sendArrow(_ direction: ArrowDirection) {
        let prefix: UInt8 = applicationCursorKeys ? 0x4F : 0x5B
        let code: UInt8
        switch direction {
        case .up:    code = 0x41
        case .down:  code = 0x42
        case .right: code = 0x43
        case .left:  code = 0x44
        }
        sendBytes([0x1B, prefix, code])
    }

    /// Send arrow key with modifier: ESC[1;{mod}A/B/C/D Modifier codes: 2=Shift, 3=Alt, 4=Shift+Alt,
    /// 5=Ctrl, 6=Ctrl+Shift, 7=Ctrl+Alt.
    private func sendModifiedArrow(_ arrowCode: UInt8, _ flags: UIKeyModifierFlags) {
        var mod = 1
        if flags.contains(.shift)     { mod += 1 }
        if flags.contains(.alternate) { mod += 2 }
        if flags.contains(.control)   { mod += 4 }

        if mod == 1 {
            sendBytes([0x1B, applicationCursorKeys ? 0x4F : 0x5B, arrowCode])
        } else {
            let modChar = UInt8(0x30 + mod) // ASCII digit
            sendBytes([0x1B, 0x5B, 0x31, 0x3B, modChar, arrowCode])
        }
    }

    private func sendBytes(_ bytes: [UInt8]) {
        let data = Data(bytes)
        onInput?(data)
    }
}

// MARK: - UITextInput helper types

private class TerminalTextPosition: UITextPosition {
    let offset: Int
    init(offset: Int) {
        self.offset = offset
        super.init()
    }
}

private class TerminalTextRange: UITextRange {
    let range: NSRange
    init(range: NSRange) {
        self.range = range
        super.init()
    }
    override var start: UITextPosition { TerminalTextPosition(offset: range.location) }
    override var end: UITextPosition { TerminalTextPosition(offset: range.upperBound) }
    override var isEmpty: Bool { range.length == 0 }
}

// MARK: - Hardware Ctrl+key mapping

// [Psyche#277] BEGIN control-key-mapper
/// Maps the key pressed together with Control to the byte a terminal expects.
enum TerminalControlKeyMapper {
    /// `characters` is the key WITHOUT modifiers (`UIKey.charactersIgnoringModifiers`).
    static func controlCode(for characters: String) -> UInt8? {
        guard characters.count == 1, let ch = characters.first, let ascii = ch.asciiValue else { return nil }
        switch ch {
        case "a"..."z", "A"..."Z":
            return ascii & 0x1F
        case "@", "2":      return 0x00
        case "[", "3":      return 0x1B
        case "\\", "4":     return 0x1C
        case "]", "5":      return 0x1D
        case "^", "6":      return 0x1E
        case "_", "-", "/", "7": return 0x1F
        case "?", "8":      return 0x7F
        default:            return nil
        }
    }
}
// [Psyche#277] END control-key-mapper
