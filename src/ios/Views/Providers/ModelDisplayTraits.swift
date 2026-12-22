import SwiftUI

// MARK: - ModelDisplayTraits (Phase A of System-Provider unification)

struct ModelDisplayTraits {
    /// True when the model runs locally with no network / no API key (the built-in Apple TTS/ASR today; any
    /// future on-device engine).
    let isOffline: Bool
    /// True when the model needs a provider credential to be usable.
    let requiresCredential: Bool
    /// One-line subtitle under the model name (e.g. "iOS built-in, works offline"), or nil to fall back to
    /// the model id.
    let subtitle: String?
    /// SF Symbol shown as the model's leading glyph.
    let iconSymbol: String
    /// Tint for the leading glyph.
    let tint: Color
}

extension ModelEntry {
    /// Presentation traits for this entry - the single source the picker renders from.
    @MainActor
    var displayTraits: ModelDisplayTraits {
        let isSystem = VoiceProviderResolver.isSystemEntry(providerInstanceId)
        let m = model.capabilities.supportedModalities
        let isTTS = m.contains(.audioOutput)
        let isASR = m.contains(.audioInput)

        if isSystem {
            let isOnlineASR = id.hasSuffix("/system-asr-online")
            let subtitle: String
            if isOnlineASR {
                subtitle = AppLocalized("iOS built-in, needs network", comment: "Cloud built-in ASR subtitle")
            } else {
                subtitle = AppLocalized("iOS built-in, works offline", comment: "Built-in engine subtitle")
            }
            return ModelDisplayTraits(
                isOffline: !isOnlineASR,
                requiresCredential: false,
                subtitle: subtitle,
                iconSymbol: isTTS ? "speaker.wave.2.fill" : (isASR ? "mic.fill" : "cpu"),
                tint: .blue)
        }

        let symbol: String
        if isTTS { symbol = "speaker.wave.2" }
        else if isASR { symbol = "waveform.badge.mic" }
        else if m.contains(.imageOutput) { symbol = "photo" }
        else { symbol = "circle.fill" }
        return ModelDisplayTraits(
            isOffline: false,
            requiresCredential: true,
            subtitle: nil,
            iconSymbol: symbol,
            tint: Self.providerTint(model.provider))
    }

    /// Brand-ish tint for a provider name (was `providerColor` inline in the picker).
    static func providerTint(_ provider: String) -> Color {
        switch provider {
        case "Anthropic": return .purple
        case "Google", "Google Gemini": return .blue
        case "OpenAI": return .green
        case "Antigravity": return .orange
        case "OpenRouter": return .cyan
        default: return .gray
        }
    }
}
