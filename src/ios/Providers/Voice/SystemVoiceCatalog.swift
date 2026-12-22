import Foundation
import AVFoundation
import SwiftUI

// MARK: - System Voice Preferences (Stage 1)
enum SystemVoicePreferences {
    private static let pitchKey  = "speechPitch"

    /// Pitch multiplier (0.5 - 2.0).
    static var pitch: Float {
        get { UserDefaults.standard.object(forKey: pitchKey) as? Float ?? 1.0 }
        set { UserDefaults.standard.set(newValue, forKey: pitchKey) }
    }

    /// Volume (0.0 - 1.0).
    static var volume: Float {
        get { ReadAloudVolume.read(UserDefaults.standard) }
        set { ReadAloudVolume.write(newValue, to: UserDefaults.standard) }
    }
}

// MARK: - System Voice Catalog (Stage 1)

@MainActor
enum SystemVoiceCatalog {

    private static let logger = AppLogger(category: "SystemVoiceCatalog")

    /// Quality rank for sorting: Premium (best) → Enhanced → Default.
    private static func qualityRank(_ q: AVSpeechSynthesisVoiceQuality) -> Int {
        switch q {
        case .premium:  return 0
        case .enhanced: return 1
        default:        return 2
        }
    }

    /// Star suffix marking the download tier: Premium ★★★, Enhanced ★★, Default none.
    private static func qualityStars(_ q: AVSpeechSynthesisVoiceQuality) -> String {
        switch q {
        case .premium:  return " ★★★"
        case .enhanced: return " ★★"
        default:        return ""
        }
    }

    /// Base language codes worth showing.
    static func allowedLanguageCodes() -> Set<String> {
        let appUI: Set<String> = ["de", "en", "fr", "ja", "ko", "ru", "zh"]
        let preferred = Locale.preferredLanguages.compactMap { tag -> String? in
            Locale(identifier: tag).language.languageCode?.identifier.lowercased()
        }
        return appUI.union(preferred)
    }

    /// Base language code of a voice ("zh-CN" → "zh"), lowercased.
    private static func baseLang(_ voice: AVSpeechSynthesisVoice) -> String {
        String(voice.language.prefix(while: { $0 != "-" && $0 != "_" })).lowercased()
    }

    /// Filter out Novelty + Eloquence voices and languages outside the allowed set, then sort by quality →
    /// language → name.
    static func filteredAndSortedVoices() -> [AVSpeechSynthesisVoice] {
        let all = AVSpeechSynthesisVoice.speechVoices()
        let allowed = allowedLanguageCodes()

        let usable = all.filter { voice in
            if #available(iOS 17, *) {
                if voice.voiceTraits.contains(.isNoveltyVoice) { return false }
            } else if voice.identifier.hasPrefix("com.apple.speech.synthesis.voice.") {
                return false
            }
            if voice.identifier.lowercased().contains("eloquence") { return false }
            if !allowed.contains(baseLang(voice)) { return false }
            return true
        }

        return usable.sorted { a, b in
            let qa = qualityRank(a.quality), qb = qualityRank(b.quality)
            if qa != qb { return qa < qb }
            if a.language != b.language { return a.language < b.language }
            return a.name < b.name
        }
    }

    /// Gender word, LOCALIZED to the current UI language.
    private static func genderWord(for voice: AVSpeechSynthesisVoice) -> String? {
        guard #available(iOS 17, *) else { return nil }
        switch voice.gender {
        case .male:   return AppLocalized("Male voice", comment: "TTS voice gender label")
        case .female: return AppLocalized("Female voice", comment: "TTS voice gender label")
        default:      return nil
        }
    }

    /// Human-readable model name: "{name} ({localized language}, {localized gender} {quality★})".
    static func displayName(for voice: AVSpeechSynthesisVoice) -> String {
        let langName = Locale.current.localizedString(forLanguageCode: baseLang(voice))?
            .capitalized(with: Locale.current) ?? voice.language.uppercased()
        var bits: [String] = [langName]
        if let g = genderWord(for: voice) { bits.append(g) }
        let inner = bits.joined(separator: ", ")
        return "\(voice.name) (\(inner))\(qualityStars(voice.quality))"
    }

    /// Dynamic TTS models - one per filtered/sorted voice.
    static func ttsModels() -> [LLMModel] {
        filteredAndSortedVoices().map { voice in
            LLMModel(
                id: voice.identifier,
                displayName: displayName(for: voice),
                provider: SystemVoiceProvider.builtinProviderId,
                modalityOverride: [.audioOutput]
            )
        }
    }

    // MARK: - Synthesize a ModelEntry from a System composite id

    /// Prefix a model id into a System composite entry id.
    private static func systemEntry(modelId: String, displayName: String,
                                    modality: ModelModality) -> ModelEntry {
        ModelEntry(
            providerInstanceId: SystemVoiceProvider.builtinProviderId,
            model: LLMModel(id: modelId, displayName: displayName,
                            provider: SystemVoiceProvider.builtinProviderId,
                            modalityOverride: modality),
            isHidden: true)
    }

    /// Resolve a System engine composite id to its virtual ModelEntry, or nil if the id is not a System id.
    static func entry(forCompositeId id: String) -> ModelEntry? {
        let sentinel = SystemVoiceProvider.builtinProviderId
        guard id == sentinel || id.hasPrefix(sentinel + "/") else { return nil }
        let suffix = id == sentinel ? "" : String(id.dropFirst(sentinel.count + 1))

        if suffix.contains(".") {
            let voiceId = suffix
            let name: String
            if let voice = AVSpeechSynthesisVoice(identifier: voiceId) {
                name = displayName(for: voice)
            } else {
                let parts = voiceId.split(separator: ".").map(String.init)
                let leaf = parts.last ?? voiceId
                let lang = parts.count >= 2 ? parts[parts.count - 2] : ""
                let notInstalled = AppLocalized("not installed", comment: "voice pack not downloaded")
                name = lang.isEmpty ? "\(leaf) · \(notInstalled)" : "\(leaf) (\(lang)) · \(notInstalled)"
            }
            return systemEntry(modelId: voiceId, displayName: name, modality: [.audioOutput])
        }

        switch suffix {
        case "system-tts", "output":
            return systemEntry(modelId: "system-tts",
                               displayName: AppLocalized("System Voice (Auto)", comment: "Built-in TTS auto-by-language option"),
                               modality: [.audioOutput])
        case "system-asr-online":
            return systemEntry(modelId: "system-asr-online",
                               displayName: AppLocalized("System Recognition (Online)", comment: "Built-in cloud ASR option"),
                               modality: [.audioInput])
        case "system-asr-offline":
            return systemEntry(modelId: "system-asr-offline",
                               displayName: AppLocalized("System Recognition (Offline)", comment: "Built-in on-device ASR option"),
                               modality: [.audioInput])
        default:
            return systemEntry(modelId: "system-asr",
                               displayName: AppLocalized("System Speech Recognition", comment: "Built-in ASR option"),
                               modality: [.audioInput])
        }
    }

    /// Install the availableVoicesDidChangeNotification observer once.
    static func startObservingVoiceChanges() {
        SystemVoiceRoster.shared.startObserving()
    }
}

// MARK: - Observable roster revision
@MainActor
final class SystemVoiceRoster: ObservableObject {
    static let shared = SystemVoiceRoster()

    /// Bumped each time the available-voices roster changes.
    @Published private(set) var revision = 0

    private let logger = AppLogger(category: "SystemVoiceRoster")
    private var observerInstalled = false

    private init() {}

    func startObserving() {
        guard !observerInstalled else { return }
        guard #available(iOS 17, *) else { observerInstalled = true; return }
        observerInstalled = true
        NotificationCenter.default.addObserver(
            forName: AVSpeechSynthesizer.availableVoicesDidChangeNotification,
            object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.revision &+= 1
                self.logger.info("available voices changed → revision \(self.revision)")
            }
        }
    }
}
