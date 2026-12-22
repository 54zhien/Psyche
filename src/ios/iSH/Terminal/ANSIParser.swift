//
//  ANSIParser.swift
//  Psyche
//

import Foundation

// MARK: - Parsed Actions

/// Actions emitted by the parser.
enum ParsedAction {
    /// A printable character to display.
    case printable(Character)

    /// A C0 control character (BEL, BS, HT, LF, VT, FF, CR).
    case controlChar(UInt8)

    /// CSI sequence: ESC [ params intermediate finalByte params are semicolon-separated integers,
    /// intermediate is optional prefix char.
    case csiDispatch(params: [Int], intermediate: Character?, finalByte: Character)

    /// ESC sequence: ESC followed by a single character.
    case escDispatch(Character)

    /// OSC string: ESC ] Ps ; Pt ST.
    case oscDispatch(command: Int, payload: String)
}

// MARK: - Parser State Machine

/// VT100/xterm escape sequence parser.
final class ANSIParser {
    private static let maxParameterValue = 65_535
    private static let maxCSIParameters = 64
    private static let maxOSCPayloadBytes = 1_048_576

    /// Parser states.
    private enum State {
        case ground
        case escape
        case escapeIntermediate
        case csiEntry
        case csiParam
        case csiIntermediate
        case oscString
        case oscParam
    }

    private var state: State = .ground

    private var csiParams: [Int] = []
    private var currentParam: Int = 0
    private var hasParam: Bool = false
    private var csiIntermediate: Character?
    /// Set once a sequence exceeds its bound; the rest of the sequence is swallowed and the dispatch is
    /// dropped.
    private var csiOverflow: Bool = false

    private var oscCommand: Int = 0
    private var oscPayload: String = ""
    private var oscHasCommand: Bool = false
    /// UTF-8 byte cost of `oscPayload`, tracked so the cap check does not walk the string per byte.
    private var oscPayloadBytes: Int = 0
    private var oscOverflow: Bool = false

    private var escIntermediate: Character?

    private var utf8Buffer: [UInt8] = []
    private var utf8Remaining: Int = 0

    /// Feed raw data to the parser, emitting actions via the callback.
    func feed(_ data: Data, action: (ParsedAction) -> Void) {
        for byte in data {
            processByte(byte, action: action)
        }
    }

    /// Feed raw bytes to the parser.
    func feed(_ bytes: [UInt8], action: (ParsedAction) -> Void) {
        for byte in bytes {
            processByte(byte, action: action)
        }
    }

    /// Reset parser state.
    func reset() {
        state = .ground
        csiParams = []
        currentParam = 0
        hasParam = false
        csiIntermediate = nil
        csiOverflow = false
        oscCommand = 0
        oscPayload = ""
        oscHasCommand = false
        oscPayloadBytes = 0
        oscOverflow = false
        escIntermediate = nil
        utf8Buffer = []
        utf8Remaining = 0
    }

    // MARK: - Bounded accumulation

    /// Saturate instead of trapping when a long digit string would overflow.
    private func accumulateCSIParamDigit(_ byte: UInt8) {
        let digit = Int(byte - 0x30)
        if currentParam > (Self.maxParameterValue - digit) / 10 {
            currentParam = Self.maxParameterValue
        } else {
            currentParam = currentParam * 10 + digit
        }
        hasParam = true
    }

    private func accumulateOSCCommandDigit(_ byte: UInt8) {
        let digit = Int(byte - 0x30)
        if oscCommand > (Self.maxParameterValue - digit) / 10 {
            oscCommand = Self.maxParameterValue
        } else {
            oscCommand = oscCommand * 10 + digit
        }
        oscHasCommand = true
    }

    /// Append one parameter, marking the sequence over-long instead of growing the dispatch array without
    /// bound.
    private func appendCSIParam(_ value: Int) {
        guard !csiOverflow else { return }
        guard csiParams.count < Self.maxCSIParameters else {
            csiOverflow = true
            return
        }
        csiParams.append(value)
    }

    private func resetCSIAccumulation() {
        csiParams = []
        currentParam = 0
        hasParam = false
        csiIntermediate = nil
        csiOverflow = false
    }

    /// Dispatch a finished CSI sequence and return to ground.
    private func finishCSI(_ finalByte: UInt8, action: (ParsedAction) -> Void) {
        defer {
            resetCSIAccumulation()
            state = .ground
        }
        guard !csiOverflow else { return }
        if hasParam {
            guard csiParams.count < Self.maxCSIParameters else { return }
            csiParams.append(currentParam)
        }
        action(.csiDispatch(
            params: csiParams,
            intermediate: csiIntermediate,
            finalByte: Character(UnicodeScalar(finalByte))
        ))
    }

    private func resetOSCAccumulation() {
        oscCommand = 0
        oscPayload = ""
        oscHasCommand = false
        oscPayloadBytes = 0
        oscOverflow = false
    }

    /// Finish an OSC string on BEL / ESC.
    private func finishOSC(action: (ParsedAction) -> Void) {
        let command = oscCommand
        let payload = oscPayload
        let dropped = oscOverflow
        resetOSCAccumulation()
        state = .ground
        guard !dropped else { return }
        action(.oscDispatch(command: command, payload: payload))
    }

    // MARK: - Private

    private func processByte(_ byte: UInt8, action: (ParsedAction) -> Void) {
        if utf8Remaining > 0 {
            if byte & 0xC0 == 0x80 {
                utf8Buffer.append(byte)
                utf8Remaining -= 1
                if utf8Remaining == 0 {
                    if let str = String(bytes: utf8Buffer, encoding: .utf8),
                       let char = str.first {
                        action(.printable(char))
                    }
                    utf8Buffer.removeAll()
                }
                return
            } else {
                utf8Buffer.removeAll()
                utf8Remaining = 0
            }
        }

        switch state {
        case .ground:
            processGround(byte, action: action)
        case .escape:
            processEscape(byte, action: action)
        case .escapeIntermediate:
            processEscapeIntermediate(byte, action: action)
        case .csiEntry:
            processCSIEntry(byte, action: action)
        case .csiParam:
            processCSIParam(byte, action: action)
        case .csiIntermediate:
            processCSIIntermediate(byte, action: action)
        case .oscParam:
            processOSCParam(byte, action: action)
        case .oscString:
            processOSCString(byte, action: action)
        }
    }

    // MARK: - Ground State

    private func processGround(_ byte: UInt8, action: (ParsedAction) -> Void) {
        switch byte {
        case 0x1B:
            state = .escape
        case 0x00...0x1A, 0x1C...0x1F:
            action(.controlChar(byte))
        case 0x20...0x7E:
            action(.printable(Character(UnicodeScalar(byte))))
        case 0x7F:
            break
        case 0xC0...0xDF:
            utf8Buffer = [byte]
            utf8Remaining = 1
        case 0xE0...0xEF:
            utf8Buffer = [byte]
            utf8Remaining = 2
        case 0xF0...0xF7:
            utf8Buffer = [byte]
            utf8Remaining = 3
        default:
            break
        }
    }

    // MARK: - Escape State

    private func processEscape(_ byte: UInt8, action: (ParsedAction) -> Void) {
        switch byte {
        case 0x5B:
            resetCSIAccumulation()
            state = .csiEntry
        case 0x5D:
            resetOSCAccumulation()
            state = .oscParam
        case 0x20...0x2F:
            escIntermediate = Character(UnicodeScalar(byte))
            state = .escapeIntermediate
        case 0x30...0x7E:
            action(.escDispatch(Character(UnicodeScalar(byte))))
            state = .ground
        case 0x1B:
            break
        default:
            state = .ground
        }
    }

    // MARK: - Escape Intermediate

    private func processEscapeIntermediate(_ byte: UInt8, action: (ParsedAction) -> Void) {
        switch byte {
        case 0x20...0x2F:
            escIntermediate = Character(UnicodeScalar(byte))
        case 0x30...0x7E:
            action(.escDispatch(Character(UnicodeScalar(byte))))
            state = .ground
        case 0x1B:
            state = .escape
        default:
            state = .ground
        }
    }

    // MARK: - CSI States

    private func processCSIEntry(_ byte: UInt8, action: (ParsedAction) -> Void) {
        switch byte {
        case 0x30...0x39:
            accumulateCSIParamDigit(byte)
            state = .csiParam
        case 0x3B:
            appendCSIParam(0)
            state = .csiParam
        case 0x3C...0x3F:
            csiIntermediate = Character(UnicodeScalar(byte))
            state = .csiParam
        case 0x20...0x2F:
            csiIntermediate = Character(UnicodeScalar(byte))
            state = .csiIntermediate
        case 0x40...0x7E: // @ to ~ — final byte with no params
            finishCSI(byte, action: action)
        case 0x1B:
            state = .escape
        default:
            state = .ground
        }
    }

    private func processCSIParam(_ byte: UInt8, action: (ParsedAction) -> Void) {
        switch byte {
        case 0x30...0x39:
            accumulateCSIParamDigit(byte)
        case 0x3B:
            appendCSIParam(hasParam ? currentParam : 0)
            currentParam = 0
            hasParam = false
        case 0x3C...0x3F:
            if csiIntermediate == nil {
                csiIntermediate = Character(UnicodeScalar(byte))
            }
        case 0x20...0x2F:
            if hasParam {
                appendCSIParam(currentParam)
                currentParam = 0
                hasParam = false
            }
            csiIntermediate = csiIntermediate ?? Character(UnicodeScalar(byte))
            state = .csiIntermediate
        case 0x40...0x7E:
            finishCSI(byte, action: action)
        case 0x1B:
            state = .escape
        default:
            state = .ground
        }
    }

    private func processCSIIntermediate(_ byte: UInt8, action: (ParsedAction) -> Void) {
        switch byte {
        case 0x20...0x2F:
            break
        case 0x40...0x7E:
            finishCSI(byte, action: action)
        case 0x1B:
            state = .escape
        default:
            state = .ground
        }
    }

    // MARK: - OSC States

    private func processOSCParam(_ byte: UInt8, action: (ParsedAction) -> Void) {
        switch byte {
        case 0x30...0x39:
            accumulateOSCCommandDigit(byte)
        case 0x3B:
            state = .oscString
        case 0x07:
            finishOSC(action: action)
        case 0x1B:
            finishOSC(action: action)
            state = .escape
        default:
            state = .ground
        }
    }

    private func processOSCString(_ byte: UInt8, action: (ParsedAction) -> Void) {
        switch byte {
        case 0x07:
            finishOSC(action: action)
        case 0x1B:
            finishOSC(action: action)
            state = .escape
        case 0x20...0x7E, 0x80...0xFF:
            guard !oscOverflow else { break }
            let cost = byte < 0x80 ? 1 : 2
            guard oscPayloadBytes + cost <= Self.maxOSCPayloadBytes else {
                oscOverflow = true
                oscPayload = ""
                oscPayloadBytes = 0
                break
            }
            oscPayload.append(Character(UnicodeScalar(byte)))
            oscPayloadBytes += cost
        default:
            break
        }
    }
}
