import Foundation

/// Soft-cap truncation for the conversation context injected into the correction prompt (design §6).
enum ConversationContextTruncator {

    /// Truncated text, plus whether truncation happened (the caller appends "…" so the model knows it is
    /// reading an excerpt, not a complete message - design §6).
    struct Result: Equatable {
        let text: String
        let wasTruncated: Bool
    }

    static func truncate(_ text: String,
                         softLimit: Int = VoiceCorrectionConfig.contextSoftLimit,
                         hardCeiling: Int = VoiceCorrectionConfig.contextHardCeiling) -> Result {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return Result(text: "", wasTruncated: false) }

        let chars = Array(trimmed)
        if chars.count <= softLimit {
            return Result(text: trimmed, wasTruncated: false)
        }

        let scanEnd = min(chars.count, hardCeiling)
        var cut: Int?
        var i = softLimit
        while i < scanEnd {
            if SentenceSplitter.isTerminator(chars[i]) {
                cut = i + 1
                break
            }
            i += 1
        }

        if let cut {
            let body = String(chars[0..<cut])
            return Result(text: body + "…", wasTruncated: true)
        }

        let body = String(chars[0..<softLimit])
        return Result(text: body + "…", wasTruncated: true)
    }
}
