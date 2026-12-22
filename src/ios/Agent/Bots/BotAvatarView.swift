//
//  BotAvatarView.swift
//  Psyche
//

import SwiftUI

struct BotAvatarView: View {
    let name: String
    let size: CGFloat
    /// Optional ring drawn around the circle, used by stacked room avatars with the adaptive app background
    /// color (`PsycheColors.bgCanvas`).
    var ringColor: Color? = nil
    var ringWidth: CGFloat = 0

    var body: some View {
        ZStack {
            Circle()
                .fill(Self.color(for: name))
            Text(verbatim: Self.initial(for: name))
                .font(.system(size: max(7, size * 0.44), weight: .semibold))
                .foregroundStyle(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .allowsHitTesting(false)
            if let ringColor, ringWidth > 0 {
                Circle()
                    .strokeBorder(ringColor, lineWidth: ringWidth)
                    .allowsHitTesting(false)
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
    }

    /// First character of the trimmed name, uppercased for Latin letters.
    static func initial(for name: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = trimmed.first else { return "?" }
        let upper = String(first).uppercased()
        return upper.isEmpty ? String(first) : String(upper.prefix(1))
    }

    /// Deterministic palette pick.
    static func color(for name: String) -> Color {
        let key = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in key.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001b3
        }
        let palette = paletteHex
        let index = Int(hash % UInt64(palette.count))
        let hex = palette[index]
        return Color(
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255
        )
    }

    /// Solid, mid-to-dark colors chosen for white-text contrast in both light and dark appearance.
    private static let paletteHex: [UInt32] = [
        0xDC2626,
        0xC2410C,
        0xB45309,
        0x15803D,
        0x0F766E,
        0x0E7490,
        0x2563EB,
        0x4F46E5,
        0x7C3AED,
        0xA21CAF,
        0xDB2777,
        0x475569,
    ]
}
