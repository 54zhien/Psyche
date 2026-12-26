import SwiftUI

/// Shared by backup and restore, cloud sync, and provider quota rows.
struct BackupActionIcon: View {
    let systemName: String
    let tint: Color
    @Environment(\.isPsycheSettings) private var settings

    var body: some View {
        PsycheIconView(systemName: systemName, size: settings ? PsycheIconMetrics.menu : PsycheIconMetrics.action)
            .foregroundStyle(settings ? PsycheColors.iconPrimary : tint)
            .frame(width: 26, height: 26)
            .accessibilityHidden(true)
    }
}

struct BackupCategoryIcon: View {
    let category: BackupCategory

    var body: some View {
        BackupActionIcon(systemName: Self.symbol(for: category), tint: Self.tint(for: category))
    }

    static func symbol(for c: BackupCategory) -> String {
        switch c {
        case .chats: return "bubble.left.and.bubble.right.fill"
        case .sharedFiles: return "doc.fill"
        case .skills: return "puzzlepiece.fill"
        case .memory: return "brain.head.profile"
        case .bots: return "bot"
        case .providers: return "link"
        case .mcpServers: return "square.stack.3d.up.fill"
        case .voiceCorrections: return "waveform"
        case .environmentVariables: return "terminal.fill"
        }
    }

    static func tint(for c: BackupCategory) -> Color {
        switch c {
        case .chats: return .blue
        case .sharedFiles: return .indigo
        case .skills: return .orange
        case .memory: return .pink
        case .bots: return .mint
        case .providers: return .teal
        case .mcpServers: return .cyan
        case .voiceCorrections: return .purple
        case .environmentVariables: return .brown
        }
    }
}
