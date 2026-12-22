//
//  TerminalBuffer.swift
//  Psyche
//

import Foundation

/// Terminal screen buffer managing a character grid with scrollback history.
final class TerminalBuffer {
    /// Number of columns.
    private(set) var cols: Int
    /// Number of rows.
    private(set) var rows: Int

    /// The character grid (rows × cols).
    var grid: [[TerminalCell]]

    /// Scrollback history (oldest first).
    var scrollback: [[TerminalCell]] = []
    /// Maximum scrollback lines.
    let maxScrollback: Int

    /// Whether scrollback is enabled (disabled for alternate buffer).
    var scrollbackEnabled: Bool = true

    /// Absolute index of scrollback[0] since the last full clear.
    private(set) var scrollbackHeadIndex: Int = 0

    // MARK: - Cursor State

    /// Cursor column (0-based).
    var cursorCol: Int = 0
    /// Cursor row (0-based).
    var cursorRow: Int = 0

    /// Saved cursor position.
    var savedCursorCol: Int = 0
    var savedCursorRow: Int = 0
    var savedCursorStyle: CursorStyle = CursorStyle()

    /// Whether the cursor is pending a wrap to the next line (set when a character is written to the last
    /// column).
    var wrapPending: Bool = false

    // MARK: - Scroll Region

    /// Top of scroll region (0-based, inclusive).
    var scrollTop: Int = 0
    /// Bottom of scroll region (0-based, inclusive).
    var scrollBottom: Int

    // MARK: - Initialization

    init(cols: Int, rows: Int, maxScrollback: Int = 2000) {
        self.cols = cols
        self.rows = rows
        self.maxScrollback = maxScrollback
        self.scrollBottom = rows - 1
        self.grid = Self.makeGrid(cols: cols, rows: rows)
    }

    private static func makeGrid(cols: Int, rows: Int) -> [[TerminalCell]] {
        Array(repeating: Array(repeating: TerminalCell.blank, count: cols), count: rows)
    }

    /// Clear scrollback and reset the head index so renderers drop their cached prefix.
    func clearScrollback() {
        scrollback.removeAll()
        scrollbackHeadIndex = 0
    }

    // MARK: - Cursor Movement

    func moveCursorTo(col: Int, row: Int) {
        cursorCol = clampCol(col)
        cursorRow = clampRow(row)
        wrapPending = false
    }

    func moveCursorToColumn(_ col: Int) {
        cursorCol = clampCol(col)
        wrapPending = false
    }

    func moveCursorUp(_ n: Int) {
        cursorRow = max(scrollTop, cursorRow - n)
        wrapPending = false
    }

    func moveCursorDown(_ n: Int) {
        cursorRow = min(scrollBottom, cursorRow + n)
        wrapPending = false
    }

    func moveCursorForward(_ n: Int) {
        cursorCol = min(cols - 1, cursorCol + n)
        wrapPending = false
    }

    func moveCursorBackward(_ n: Int) {
        cursorCol = max(0, cursorCol - n)
        wrapPending = false
    }

    // MARK: - Save/Restore Cursor

    func saveCursor(style: CursorStyle) {
        savedCursorCol = cursorCol
        savedCursorRow = cursorRow
        savedCursorStyle = style
    }

    func restoreCursor() -> CursorStyle {
        cursorCol = clampCol(savedCursorCol)
        cursorRow = clampRow(savedCursorRow)
        wrapPending = false
        return savedCursorStyle
    }

    // MARK: - Writing Characters

    /// Write a character at the cursor position with the given style.
    func writeChar(_ char: Character, style: CursorStyle, autoWrap: Bool) {
        let charWidth = Self.characterWidth(char)

        if wrapPending {
            if autoWrap {
                carriageReturn()
                lineFeed()
            }
            wrapPending = false
        }

        if charWidth == 2 && cursorCol >= cols - 1 {
            if autoWrap {
                carriageReturn()
                lineFeed()
                wrapPending = false
            } else {
                cursorCol = cols - 2
            }
        }

        if cursorRow >= 0 && cursorRow < rows && cursorCol >= 0 && cursorCol < cols {
            grid[cursorRow][cursorCol] = style.makeCell(character: char, width: UInt8(charWidth))

            if charWidth == 2 && cursorCol + 1 < cols {
                var trailer = TerminalCell.blank
                trailer.isWideTrailer = true
                trailer.foreground = style.foreground
                trailer.background = style.background
                trailer.attributes = style.attributes
                grid[cursorRow][cursorCol + 1] = trailer
            }
        }

        cursorCol += charWidth
        if cursorCol >= cols {
            cursorCol = cols - 1
            wrapPending = true
        }
    }

    // MARK: - Line Operations

    func carriageReturn() {
        cursorCol = 0
        wrapPending = false
    }

    /// Line feed: move cursor down, scrolling if at bottom of scroll region.
    func lineFeed() {
        if cursorRow == scrollBottom {
            scrollUp(1)
        } else if cursorRow < rows - 1 {
            cursorRow += 1
        }
        wrapPending = false
    }

    /// Reverse index: move cursor up, scrolling down if at top of scroll region.
    func reverseIndex() {
        if cursorRow == scrollTop {
            scrollDown(1)
        } else if cursorRow > 0 {
            cursorRow -= 1
        }
        wrapPending = false
    }

    // MARK: - Scrolling

    /// Scroll the scroll region up by n lines (content moves up, new blank lines at bottom).
    func scrollUp(_ n: Int) {
        for _ in 0..<n {
            if scrollbackEnabled {
                scrollback.append(grid[scrollTop])
                if scrollback.count > maxScrollback {
                    scrollback.removeFirst()
                    scrollbackHeadIndex += 1
                }
            }
            grid.remove(at: scrollTop)
            grid.insert(blankLine(), at: scrollBottom)
        }
    }

    /// Scroll the scroll region down by n lines (content moves down, new blank lines at top).
    func scrollDown(_ n: Int) {
        for _ in 0..<n {
            grid.remove(at: scrollBottom)
            grid.insert(blankLine(), at: scrollTop)
        }
    }

    // MARK: - Erase Operations

    /// Erase in display - mode 0: from cursor to end of display - mode 1: from start of display to cursor -
    /// mode 2: entire display - mode 3: entire display + scrollback.
    func eraseInDisplay(_ mode: Int) {
        switch mode {
        case 0:
            eraseInLine(0)
            for r in (cursorRow + 1)..<rows {
                grid[r] = blankLine()
            }
        case 1:
            eraseInLine(1)
            for r in 0..<cursorRow {
                grid[r] = blankLine()
            }
        case 2:
            for r in 0..<rows {
                grid[r] = blankLine()
            }
        case 3:
            for r in 0..<rows {
                grid[r] = blankLine()
            }
            scrollback.removeAll()
            scrollbackHeadIndex = 0
        default:
            break
        }
    }

    /// Erase in line - mode 0: from cursor to end of line - mode 1: from start of line to cursor - mode 2:
    /// entire line.
    func eraseInLine(_ mode: Int) {
        guard cursorRow >= 0 && cursorRow < rows else { return }
        switch mode {
        case 0:
            for c in cursorCol..<cols {
                grid[cursorRow][c] = .blank
            }
        case 1:
            for c in 0...min(cursorCol, cols - 1) {
                grid[cursorRow][c] = .blank
            }
        case 2:
            grid[cursorRow] = blankLine()
        default:
            break
        }
    }

    /// Erase n characters from cursor position.
    func eraseCharacters(_ n: Int) {
        guard cursorRow >= 0 && cursorRow < rows else { return }
        let end = min(cursorCol + n, cols)
        for c in cursorCol..<end {
            grid[cursorRow][c] = .blank
        }
    }

    // MARK: - Insert/Delete Lines

    /// Insert n blank lines at cursor row, scrolling down within scroll region.
    func insertLines(_ n: Int) {
        guard cursorRow >= scrollTop && cursorRow <= scrollBottom else { return }
        let count = min(n, scrollBottom - cursorRow + 1)
        for _ in 0..<count {
            if scrollBottom < rows {
                grid.remove(at: scrollBottom)
            }
            grid.insert(blankLine(), at: cursorRow)
        }
    }

    /// Delete n lines at cursor row, scrolling up within scroll region.
    func deleteLines(_ n: Int) {
        guard cursorRow >= scrollTop && cursorRow <= scrollBottom else { return }
        let count = min(n, scrollBottom - cursorRow + 1)
        for _ in 0..<count {
            grid.remove(at: cursorRow)
            grid.insert(blankLine(), at: scrollBottom)
        }
    }

    /// Insert n blank characters at cursor, shifting existing characters right.
    func insertCharacters(_ n: Int) {
        guard cursorRow >= 0 && cursorRow < rows else { return }
        let count = min(n, cols - cursorCol)
        for _ in 0..<count {
            grid[cursorRow].removeLast()
            grid[cursorRow].insert(.blank, at: cursorCol)
        }
    }

    /// Delete n characters at cursor, shifting remaining characters left.
    func deleteCharacters(_ n: Int) {
        guard cursorRow >= 0 && cursorRow < rows else { return }
        let count = min(n, cols - cursorCol)
        for _ in 0..<count {
            grid[cursorRow].remove(at: cursorCol)
            grid[cursorRow].append(.blank)
        }
    }

    // MARK: - Scroll Region

    /// Set scroll region (1-based top and bottom, as received from CSI).
    func setScrollRegion(top: Int, bottom: Int) {
        let t = max(0, top - 1)
        let b = min(rows - 1, bottom - 1)
        guard t < b else { return }
        scrollTop = t
        scrollBottom = b
    }

    /// Reset scroll region to full screen.
    func resetScrollRegion() {
        scrollTop = 0
        scrollBottom = rows - 1
    }

    // MARK: - Resize

    /// Resize the buffer, preserving as much content as possible.
    func resize(newCols: Int, newRows: Int) {
        guard newCols > 0 && newRows > 0 else { return }

        var newGrid = Self.makeGrid(cols: newCols, rows: newRows)

        let copyRows = min(rows, newRows)
        let copyCols = min(cols, newCols)
        for r in 0..<copyRows {
            for c in 0..<copyCols {
                newGrid[r][c] = grid[r][c]
            }
        }

        grid = newGrid
        cols = newCols
        rows = newRows
        scrollTop = 0
        scrollBottom = newRows - 1
        cursorCol = min(cursorCol, newCols - 1)
        cursorRow = min(cursorRow, newRows - 1)
        wrapPending = false
    }

    // MARK: - Tab Stops

    /// Move cursor to next tab stop (every 8 columns).
    func tabForward() {
        let nextTab = ((cursorCol / 8) + 1) * 8
        cursorCol = min(nextTab, cols - 1)
        wrapPending = false
    }

    // MARK: - Helpers

    private func blankLine() -> [TerminalCell] {
        Array(repeating: TerminalCell.blank, count: cols)
    }

    private func clampCol(_ c: Int) -> Int {
        max(0, min(c, cols - 1))
    }

    private func clampRow(_ r: Int) -> Int {
        max(0, min(r, rows - 1))
    }

    /// Determine character display width (1 for most, 2 for CJK/emoji fullwidth).
    static func characterWidth(_ char: Character) -> Int {
        guard let scalar = char.unicodeScalars.first else { return 1 }
        let v = scalar.value

        if char.unicodeScalars.count > 1 {
            for s in char.unicodeScalars {
                if s.value == 0xFE0F ||
                   s.value == 0x200D {
                    return 2
                }
            }
            if v >= 0x1F000 {
                return 2
            }
        }

        if (v >= 0x231A && v <= 0x231B) ||
           (v >= 0x23E9 && v <= 0x23F3) ||
           v == 0x23F0 ||
           v == 0x23F3 ||
           (v >= 0x25AA && v <= 0x25AB) ||
           v == 0x25B6 || v == 0x25C0 ||
           (v >= 0x25FB && v <= 0x25FE) ||
           (v >= 0x2600 && v <= 0x2604) ||
           v == 0x260E || v == 0x2611 ||
           (v >= 0x2614 && v <= 0x2615) ||
           v == 0x2618 ||
           v == 0x261D ||
           v == 0x2620 ||
           (v >= 0x2622 && v <= 0x2623) ||
           v == 0x2626 || v == 0x262A ||
           (v >= 0x262E && v <= 0x262F) ||
           (v >= 0x2638 && v <= 0x263A) ||
           v == 0x2640 || v == 0x2642 ||
           (v >= 0x2648 && v <= 0x2653) ||
           (v >= 0x265F && v <= 0x2660) ||
           v == 0x2663 || v == 0x2665 ||
           v == 0x2666 || v == 0x2668 ||
           v == 0x267B || v == 0x267E ||
           v == 0x267F ||
           (v >= 0x2692 && v <= 0x2697) ||
           v == 0x2699 || v == 0x269B ||
           v == 0x269C ||
           (v >= 0x26A0 && v <= 0x26A1) ||
           (v >= 0x26AA && v <= 0x26AB) ||
           (v >= 0x26B0 && v <= 0x26B1) ||
           (v >= 0x26BD && v <= 0x26BE) ||
           (v >= 0x26C4 && v <= 0x26C5) ||
           v == 0x26CE || v == 0x26CF ||
           v == 0x26D1 ||
           (v >= 0x26D3 && v <= 0x26D4) ||
           (v >= 0x26E9 && v <= 0x26EA) ||
           (v >= 0x26F0 && v <= 0x26F5) ||
           (v >= 0x26F7 && v <= 0x26FA) ||
           v == 0x26FD ||
           (v >= 0x2702 && v <= 0x2705) ||
           (v >= 0x2708 && v <= 0x270D) ||
           v == 0x270F ||
           v == 0x2712 ||
           v == 0x2714 || v == 0x2716 ||
           v == 0x271D ||
           v == 0x2721 ||
           v == 0x2728 ||
           (v >= 0x2733 && v <= 0x2734) ||
           v == 0x2744 || v == 0x2747 ||
           v == 0x274C || v == 0x274E ||
           (v >= 0x2753 && v <= 0x2755) ||
           v == 0x2757 ||
           (v >= 0x2763 && v <= 0x2764) ||
           (v >= 0x2795 && v <= 0x2797) ||
           v == 0x27A1 || v == 0x27B0 ||
           v == 0x27BF ||
           (v >= 0x2934 && v <= 0x2935) ||
           (v >= 0x2B05 && v <= 0x2B07) ||
           (v >= 0x2B1B && v <= 0x2B1C) ||
           v == 0x2B50 || v == 0x2B55 ||
           v == 0x3030 || v == 0x303D ||
           v == 0x3297 || v == 0x3299 ||
           (v >= 0x1F000 && v <= 0x1FAFF) ||
           (v >= 0xE0020 && v <= 0xE007F) {
            return 2
        }

        if (v >= 0x1100 && v <= 0x115F) ||
           v == 0x2329 || v == 0x232A ||
           (v >= 0x2E80 && v <= 0x303E) ||
           (v >= 0x3040 && v <= 0x33BF) ||
           (v >= 0x3400 && v <= 0x4DBF) ||
           (v >= 0x4E00 && v <= 0x9FFF) ||
           (v >= 0xA000 && v <= 0xA4CF) ||
           (v >= 0xAC00 && v <= 0xD7AF) ||
           (v >= 0xF900 && v <= 0xFAFF) ||
           (v >= 0xFE10 && v <= 0xFE6F) ||
           (v >= 0xFF01 && v <= 0xFF60) ||
           (v >= 0xFFE0 && v <= 0xFFE6) ||
           (v >= 0x20000 && v <= 0x2FFFF) ||
           (v >= 0x30000 && v <= 0x3FFFF) {
            return 2
        }
        return 1
    }
}
