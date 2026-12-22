import SwiftUI

// MARK: - VoiceDirection

enum VoiceDirection {
    case input
    case output

    var pickerTitle: LocalizedStringKey {
        self == .input ? "Voice Input" : "Voice Output"
    }

    /// Explanation of the modality filter shown at the top of the model picker, so the user understands why
    /// only certain models qualify (chat LLMs that merely accept audio do not appear).
    var filterNote: String {
        self == .input
            ? AppLocalized("Only dedicated speech-to-text models are listed — those whose only input is audio (e.g. Whisper). Multimodal chat models that can also hear audio are not shown.", comment: "Voice input filter explanation")
            : AppLocalized("Only dedicated text-to-speech models are listed — those whose only output is audio (e.g. TTS voices). Multimodal chat models are not shown.", comment: "Voice output filter explanation")
    }

    /// Whether `model` is a dedicated voice model for this direction.
    func isVoiceModel(_ model: LLMModel) -> Bool {
        let m = model.capabilities.supportedModalities
        switch self {
        case .input:
            return m.inputs == .audioInput
        case .output:
            return m.outputs == .audioOutput && !m.contains(.audioInput)
        }
    }
}
