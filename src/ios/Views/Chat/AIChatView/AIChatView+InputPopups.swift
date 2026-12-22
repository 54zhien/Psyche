//
//  AIChatView+InputPopups.swift
//  Psyche
//

import AVFoundation
import AVKit
import Combine
import GameController
import PhotosUI
import QuickLook
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import WebKit

extension AIChatView {
    /// Single overlay containing whichever input popup is active (slash or `@`-mention).
    private static let slashPickerTopReserve: CGFloat = 260
    private static let slashPickerBottomMargin: CGFloat = 16
    /// Locked popup height: shows up to 4 rows, then scrolls.
    private static let slashPickerRowHeight: CGFloat = 54
    private static let slashPickerVisibleRows: Int = 4
    private static let slashPickerFixedHeight: CGFloat =
        slashPickerRowHeight * CGFloat(slashPickerVisibleRows) + popupRowInset * 2

    @ViewBuilder
    var inputPopupOverlay: some View {
        ZStack {
            if vm.showSlashMenu && !vm.filteredSlashCommands.isEmpty {
                popupOverlayContainer(onDismiss: { vm.dismissSlashMenu() }) {
                    slashCommandMenu
                }
            } else if vm.showMentionMenu {
                popupOverlayContainer(onDismiss: { vm.dismissMentionMenu() }) {
                    mentionMenu
                }
            }
        }
        .animation(inputPopupAnimation, value: vm.showSlashMenu)
        .animation(inputPopupAnimation, value: vm.showMentionMenu)
    }

    private var inputPopupAnimation: Animation? {
        PsycheMotion.resolved(PsycheMotion.quick, reduceMotion: UIAccessibility.isReduceMotionEnabled)
    }

    /// Bounds of the window hosting the chat, in the same GLOBAL space `onGeometryChange(.global)` reports.
    func inputBarWindowBounds() -> CGRect {
        let window = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first(where: \.isKeyWindow)
        guard let window else { return UIScreen.main.bounds }
        return window.bounds
    }

    /// Shared transition modifier for the `/` and `@` popups.
    @ViewBuilder
    private func popupOverlayContainer<Content: View>(
        onDismiss: @escaping () -> Void,
        @ViewBuilder content: () -> Content
    ) -> some View {
        content()
            .compositingGroup()
            .transition(.asymmetric(
                insertion: .move(edge: .bottom).combined(with: .opacity),
                removal: .opacity
            ))
    }

    /// Slash command popup in the band above the composer.
    private var slashCommandMenu: some View {
        InputBarPopupChrome(maxContentWidth: maxContentWidth) {
            ScrollView {
                VStack(spacing: 0) {
                    let commands = vm.filteredSlashCommands
                    ForEach(Array(commands.enumerated()), id: \.element.id) { index, cmd in
                        let isSelected = index == vm.slashMenuSelectedIndex
                        if cmd.isSkill && index > 0 && !commands[index - 1].isSkill {
                            Divider()
                                .padding(.horizontal, 12)
                                .padding(.vertical, 3)
                        }
                        if cmd.id == "thinking" {
                            let supported = vm.currentModelSupportsReasoning
                            SlashCommandRow(
                                cmd: cmd,
                                memoryEnabled: vm.memoryEnabled,
                                thinkingLevel: vm.currentThinkingLevel,
                                thinkingSupported: supported,
                                availableLevels: vm.availableThinkingLevels,
                                onSetThinkingLevel: supported ? { level in
                                    vm.setThinkingLevel(level)
                                } : nil,
                                onToggleThinking: supported ? {
                                    let newLevel: ThinkingLevel = vm.currentThinkingLevel.isEnabled ? .off : .medium
                                    vm.setThinkingLevel(newLevel)
                                    vm.dismissSlashMenu()
                                } : nil
                            )
                            .background(SlashMenuRowHighlight(isSelected: isSelected))
                        } else {
                            Button {
                                vm.executeSlashCommand(cmd)
                            } label: {
                                SlashCommandRow(
                                    cmd: cmd,
                                    memoryEnabled: vm.memoryEnabled
                                )
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(SlashMenuButtonStyle(isSelected: isSelected))
                        }
                    }
                }
                .padding(Self.popupRowInset)
            }
            .scrollIndicators(.visible)
            .frame(height: Self.slashPickerFixedHeight)
        }
    }

    /// `@` file-mention popup - mirrors slashCommandMenu styling.
    private var mentionMenu: some View {
        let rows = vm.filteredMentionEntries
        #if DEBUG
        let preview = rows.prefix(6).map { $0.basename }.joined(separator: ",")
        print("[MentionRender] mentionMenu body filter=\"\(vm.mentionFilter)\" rows.count=\(rows.count) first6=[\(preview)]")
        #endif
        return InputBarPopupChrome(maxContentWidth: maxContentWidth) {
            VStack(spacing: 0) {
                if rows.isEmpty {
                    VStack {
                        HStack(spacing: 8) {
                            if FileMentionIndex.shared.isScanning {
                                ProgressView().scaleEffect(0.7)
                            }
                            Text(FileMentionIndex.shared.isScanning
                                 ? AppLocalized("Scanning files…")
                                 : AppLocalized("No matching files"))
                                .font(PsycheTypography.bodyMedium)
                                .foregroundStyle(PsycheColors.textSecondary)
                            Spacer()
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                        Spacer(minLength: 0)
                    }
                    .frame(height: Self.slashPickerFixedHeight)
                } else {
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVStack(spacing: 0) {
                                ForEach(Array(rows.enumerated()), id: \.offset) { index, entry in
                                    let isSelected = index == vm.mentionSelectedIndex
                                    Button {
                                        vm.selectMention(entry)
                                    } label: {
                                        MentionRow(entry: entry)
                                            .contentShape(Rectangle())
                                    }
                                    .buttonStyle(SlashMenuButtonStyle(isSelected: isSelected))
                                    .id(index)
                                }
                            }
                            .id(vm.mentionFilter)
                            .padding(Self.popupRowInset)
                        }
                        .scrollIndicators(.visible)
                        .frame(height: Self.slashPickerFixedHeight)
                        .onChange(of: vm.mentionSelectedIndex) { newIndex in
                            guard newIndex >= 0, newIndex < rows.count else { return }
                            withAnimation(inputPopupAnimation) {
                                proxy.scrollTo(newIndex, anchor: .center)
                            }
                        }
                    }
                    if FileMentionIndex.shared.isScanning {
                        HStack(spacing: 6) {
                            ProgressView().scaleEffect(0.6)
                            Text("Scanning more locations…")
                                .font(PsycheTypography.bodySmall)
                                .foregroundStyle(PsycheColors.textSecondary)
                            Spacer()
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                    }
                }
            }
        }
    }

    /// Shared surface and horizontal alignment for both autocomplete lists.
    private struct InputBarPopupChrome<Content: View>: View {
        let maxContentWidth: CGFloat?
        @ViewBuilder let content: () -> Content

        var body: some View {
            content()
                .frame(maxWidth: .infinity)
                .modifier(PsycheSurfaceModifier(radius: PsycheRadius.surface))
                .frame(maxWidth: maxContentWidth)
                .padding(.horizontal, PsycheMetrics.Composer.outerMarginH)
        }
    }


    /// A single row in the file-mention menu.
    private struct MentionRow: View {
        let entry: FileMentionEntry

        var body: some View {
            HStack(spacing: 10) {
                PsycheIconView(systemName: iconName, size: 15, fallbackWeight: .medium)
                    .foregroundStyle(PsycheColors.iconSecondary)
                    .frame(width: 20)
                VStack(alignment: .leading, spacing: 1) {
                    Text(entry.basename)
                        .font(PsycheTypography.labelLarge)
                        .foregroundStyle(PsycheColors.textPrimary)
                        .lineLimit(1)
                    Text(entry.displayPath)
                        .font(PsycheTypography.bodySmall)
                        .foregroundStyle(PsycheColors.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer()
                Text(entry.mountName ?? entry.scope.displayLabel)
                    .font(PsycheTypography.labelSmall)
                    .foregroundStyle(PsycheColors.textSecondary)
                    .lineLimit(1)
                    .padding(.horizontal, PsycheSpacing.xsPlus)
                    .padding(.vertical, PsycheSpacing.xxs)
                    .background(Capsule().fill(PsycheColors.bgTertiary))
            }
            .padding(.horizontal, PsycheSpacing.md)
            .padding(.vertical, PsycheSpacing.sm)
        }

        private var iconName: String {
            if entry.isDirectory { return "folder" }
            switch entry.scope {
            case .workspace:   return "doc.text"
            case .attachments: return "paperclip"
            case .shared:      return "folder.badge.person.crop"
            case .skills:      return "sparkles"
            case .memory:      return "brain.head.profile"
            case .mount:       return "externaldrive"
            }
        }
    }

    /// Attachment grid extracted to help the Swift type-checker.
    @ViewBuilder
    var inputAttachmentGrid: some View {
        InputAttachmentGridView(
            attachments: vm.attachments,
            loadingVideoCount: vm.loadingVideoCount,
            onRemove: { attachment in vm.removeAttachment(attachment) },
            onMove: { fromID, toID in
                withAnimation(PsycheMotion.resolved(PsycheMotion.layout, reduceMotion: UIAccessibility.isReduceMotionEnabled)) {
                    vm.moveAttachment(fromID: fromID, toID: toID)
                }
            }
        )
    }

    /// Shared focus and press feedback for autocomplete rows.
    private struct SlashMenuButtonStyle: ButtonStyle {
        let isSelected: Bool
        func makeBody(configuration: Configuration) -> some View {
            configuration.label
                .background(SlashMenuRowHighlight(isSelected: isSelected, isPressed: configuration.isPressed))
        }
    }

    /// Row highlight shared by button rows and the non-button `/thinking` row.
    private struct SlashMenuRowHighlight: View {
        let isSelected: Bool
        var isPressed: Bool = false
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            let shape = RoundedRectangle(
                cornerRadius: PsycheRadius.surface - AIChatView.popupRowInset,
                style: .continuous
            )
            shape.fill(fill)
                .overlay {
                    if isSelected {
                        shape.strokeBorder(PsycheColors.borderHeavy, lineWidth: PsycheSpacing.px)
                    }
                }
                .allowsHitTesting(false)
                .animation(PsycheMotion.resolved(PsycheMotion.quick, reduceMotion: reduceMotion), value: isSelected)
                .animation(PsycheMotion.resolved(PsycheMotion.quick, reduceMotion: reduceMotion), value: isPressed)
        }

        private var fill: Color {
            if isSelected { return PsycheColors.bgSecondary }
            if isPressed { return PsycheColors.interactiveRowPress }
            return Color.clear
        }
    }

    /// Inset between the popup card edge and the row highlight pills, on all four sides (the top/bottom
    /// share is reserved in slashPickerFixedHeight).
    fileprivate static let popupRowInset = PsycheSpacing.xsPlus

    /// Single row in the slash command menu.
    private struct SlashCommandRow: View {
        let cmd: AIChatViewModel.SlashCommand
        let memoryEnabled: Bool
        var thinkingLevel: ThinkingLevel = .off
        var thinkingSupported: Bool = true
        var availableLevels: [ThinkingLevel] = ThinkingLevel.allCases
        var onSetThinkingLevel: ((ThinkingLevel) -> Void)?
        var onToggleThinking: (() -> Void)?

        var body: some View {
            HStack(spacing: 8) {
                HStack(spacing: 10) {
                    Group {
                        if cmd.id == "thinking" {
                            PsycheIconView(.thinking, size: 16)
                        } else {
                            PsycheIconView(systemName: cmd.icon, size: 16, fallbackWeight: .medium)
                        }
                    }
                    .foregroundStyle(thinkingIconColor)
                    .frame(width: 22)
                    VStack(alignment: .leading, spacing: 1) {
                        let isThinkingActive = cmd.id == "thinking" && thinkingLevel.isEnabled && thinkingSupported
                        let titleColor = isThinkingActive ? PsycheCategoryTint.blue.color : PsycheColors.textPrimary
                        let subtitleText = (cmd.id == "thinking" && !thinkingSupported)
                            ? AppLocalized("Not supported by current model")
                            : cmd.subtitle
                        let subtitleColor = PsycheColors.textSecondary
                        Text("/\(cmd.title.lowercased())")
                            .font(PsycheTypography.labelLarge)
                            .foregroundStyle(titleColor)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Text(subtitleText)
                            .font(PsycheTypography.bodySmall)
                            .foregroundStyle(subtitleColor)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    Spacer()
                }
                .contentShape(Rectangle())
                .allowsHitTesting(cmd.id == "thinking")
                .onTapGesture { onToggleThinking?() }
                if cmd.id == "memory" {
                    PsycheIconView(systemName: memoryEnabled ? "checkmark.circle.fill" : "slash.circle", size: 16)
                        .foregroundStyle(memoryEnabled ? PsycheCategoryTint.green.color : PsycheColors.iconSecondary)
                        .accessibilityLabel(Text(
                            memoryEnabled
                                ? AppLocalized("Memory on", comment: "VoiceOver label for the memory status icon when enabled")
                                : AppLocalized("Memory off", comment: "VoiceOver label for the memory status icon when disabled")
                        ))
                }
                if cmd.id == "thinking" && thinkingSupported {
                    thinkingLevelPicker
                }
            }
            .padding(.horizontal, PsycheSpacing.md)
            .padding(.vertical, PsycheMetrics.Composer.paddingV)
            .frame(minHeight: PsycheControlHeight.standard)
        }

        private var thinkingIconColor: Color {
            let active = cmd.id == "thinking" && thinkingSupported && thinkingLevel.isEnabled
            return active ? PsycheCategoryTint.blue.color : PsycheColors.iconSecondary
        }

        private var thinkingLevelPicker: some View {
            let maxAvailable = availableLevels.last
            let isClamped = thinkingLevel.isEnabled && maxAvailable != nil && thinkingLevel > (maxAvailable ?? thinkingLevel)

            return HStack(spacing: 2) {
                ForEach(availableLevels, id: \.self) { level in
                    let isExactMatch = thinkingLevel == level
                    let isClampedHighlight = isClamped && level == maxAvailable
                    let isHighlighted = isExactMatch || isClampedHighlight

                    HStack(spacing: 1) {
                        Text(level.displayName)
                            .font(isHighlighted ? PsycheTypography.labelMedium : PsycheTypography.bodySmall)
                            .lineLimit(1)
                        if isClampedHighlight {
                            PsycheIconView(systemName: "arrow.up")
                                .font(.system(size: 8, weight: .bold))
                        }
                    }
                    .foregroundStyle(isClampedHighlight ? PsycheColors.statusWarningText : (isHighlighted ? PsycheColors.interactivePrimaryLabel : PsycheColors.textSecondary))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4)
                    .background(
                        RoundedRectangle(cornerRadius: PsycheRadius.sm, style: .continuous)
                            .fill(
                                isHighlighted
                                    ? (isClampedHighlight
                                        ? PsycheColors.statusWarningBg
                                        : PsycheColors.interactivePrimaryBg)
                                    : Color.clear
                            )
                            .shadow(color: isHighlighted ? Color.black.opacity(0.15) : .clear, radius: 1.5, x: 0, y: 1)
                    )
                    .contentShape(Rectangle())
                    .onTapGesture { onSetThinkingLevel?(isHighlighted ? .off : level) }
                    .id(level)
                }
            }
            .padding(2)
            .background(
                RoundedRectangle(cornerRadius: PsycheRadius.md, style: .continuous)
                    .fill(PsycheColors.bgTertiary)
            )
        }
    }
}
