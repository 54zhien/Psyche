//
//  TerminalKeyboardAccessory.swift
//  Psyche
//

import SwiftUI

/// Quick command bar displayed above the keyboard.
struct TerminalKeyboardAccessory: View {
    /// Send raw bytes to the terminal.
    var onInput: (Data) -> Void

    /// Sticky Ctrl modifier.
    @Binding var ctrlActive: Bool

    /// Show file browser.
    var onShowFileBrowser: () -> Void

    /// Show rootfs management.
    var onShowRootfsManagement: () -> Void

    /// Whether the input view is first responder (controls keyboard input).
    @Binding var keyboardActive: Bool

    /// Whether the software keyboard is currently visible.
    var softwareKeyboardVisible: Bool = false

    /// Paste the system pasteboard contents into the terminal.
    var onPaste: () -> Void = {}

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            quickCommandRow
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
        }
        .scrollContentBackground(.hidden)
        .fixedSize(horizontal: false, vertical: true)
        .environment(\.colorScheme, .dark)
    }

    @ViewBuilder
    private var quickCommandRow: some View {
        HStack(spacing: 8) {
                QuickCommandButton(
                    label: softwareKeyboardVisible ? AppLocalized("Hide") : AppLocalized("Show"),
                    icon: softwareKeyboardVisible ? "keyboard.chevron.compact.down" : "keyboard"
                ) {
                    if softwareKeyboardVisible {
                        keyboardActive = false
                    } else if keyboardActive {
                        keyboardActive = false
                        DispatchQueue.main.async { keyboardActive = true }
                    } else {
                        keyboardActive = true
                    }
                }

                QuickCommandButton(label: AppLocalized("Paste"), icon: "doc.on.clipboard") {
                    onPaste()
                }

                QuickCommandButton(label: "Esc", icon: "escape") {
                    onInput(Data([0x1B]))
                }

                QuickCommandButton(label: "Tab", icon: "arrow.right.to.line") {
                    onInput(Data([0x09]))
                }

                QuickCommandButton(label: "\u{23CE}", icon: "return") {
                    onInput(Data([0x0D]))
                }

                QuickCommandButton(label: "Ctrl", icon: "control", isActive: ctrlActive) {
                    ctrlActive.toggle()
                }

                QuickCommandButton(label: "\u{2191}", icon: "chevron.up") {
                    sendArrow(.up)
                }
                QuickCommandButton(label: "\u{2193}", icon: "chevron.down") {
                    sendArrow(.down)
                }
                QuickCommandButton(label: "\u{2190}", icon: "chevron.left") {
                    sendArrow(.left)
                }
                QuickCommandButton(label: "\u{2192}", icon: "chevron.right") {
                    sendArrow(.right)
                }

                QuickCommandButton(label: "C-c", icon: "xmark.circle") {
                    onInput(Data([0x03]))
                }
                QuickCommandButton(label: "C-d", icon: "eject") {
                    onInput(Data([0x04]))
                }
                QuickCommandButton(label: "C-z", icon: "pause.circle") {
                    onInput(Data([0x1A]))
                }

                QuickCommandButton(label: "Files", icon: "folder") {
                    onShowFileBrowser()
                }

                QuickCommandButton(label: "Rootfs", icon: "gear") {
                    onShowRootfsManagement()
                }
            }
    }

    private func sendArrow(_ direction: ArrowDirection) {
        let code: UInt8
        switch direction {
        case .up:    code = 0x41
        case .down:  code = 0x42
        case .right: code = 0x43
        case .left:  code = 0x44
        }
        onInput(Data([0x1B, 0x5B, code]))
    }
}
