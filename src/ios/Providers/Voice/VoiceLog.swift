import Foundation

/// Debug-only logging for the voice capture → transcription pipeline.
enum VoiceLog {
    #if DEBUG
    private static let logger = AppLogger(category: "Voice")
    #endif

    static func log(_ message: @autoclosure () -> String) {
        #if DEBUG
        logger.info("[Voice] \(message())")
        #endif
    }
}
