//
//  BridgedAssistantHeaderV3.swift
//  Psyche
//

import SwiftUI
import UIKit
import Combine
import UniformTypeIdentifiers

// MARK: - V3 Bridged Cell Views (no GeometryReader)

/// Header: avatar + "Psyche" label at the top of each assistant turn.
struct BridgedAssistantHeaderV3: View {
    @ObservedObject var message: ChatMessage
    var maxWidth: CGFloat = 0
    @State private var soulMeta: SoulMetadata = SoulStore.cachedMetadata
    /// Injected, not read from the environment.
    var onOpenSoulSettings: (() -> Void)?
    var body: some View {
        HStack(spacing: PsycheSpacing.xsPlus) {
            BotAvatarView(name: soulMeta.name.isEmpty ? "Psyche" : soulMeta.name, size: 22)
                .accessibilityHidden(true)
            Text(soulMeta.name.isEmpty ? "Psyche" : soulMeta.name)
                .font(PsycheTypography.titleMedium)
                .foregroundStyle(PsycheColors.textPrimary)
        }
        .contentShape(Rectangle())
        .onTapGesture { onOpenSoulSettings?() }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(AppLocalized("Open Soul settings"))
        .accessibilityValue(soulMeta.name.isEmpty ? "Psyche" : soulMeta.name)
        .accessibilityHint(AppLocalized("Change the assistant's name and personality"))
        .onReceive(NotificationCenter.default.publisher(for: .soulMdChanged)) { _ in
            soulMeta = SoulStore.cachedMetadata
        }
        .padding(.top, 4)
        .padding(.bottom, 0)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(maxWidth: maxWidth > 0 ? maxWidth : .infinity, alignment: .leading)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, PsycheMetrics.Conversation.rowPaddingH)
        .opacity(message.isCompactedHistory ? 0.5 : 1.0)
        .accessibilityIdentifier("assistantHeader")
    }
}
