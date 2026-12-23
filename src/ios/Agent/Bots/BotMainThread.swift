import Foundation

enum BotMainThread {
    static func defaultBotRefusal(name: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedName = trimmed.isEmpty ? "Psyche" : trimmed
        return "\(resolvedName) is the permanent Main Bot and cannot be deleted."
    }

    static func defaultBotIntroText(name: String, isMain: Bool) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedName = trimmed.isEmpty ? (isMain ? "Psyche" : "Bot") : trimmed
        if isMain {
            return "Hey! I'm \(resolvedName), your Main Bot in Psyche. I'm here as your chief helper — you can chat with me continuously in this thread, ask me to run tools, browse, manage files or memories, or set up other specialized Bots from the sidebar."
        }
        return "Hi! I'm \(resolvedName), your personal Bot in Psyche. Everything we do here stays in my own workspace and memory."
    }
}
