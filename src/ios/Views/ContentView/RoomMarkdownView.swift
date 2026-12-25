import SwiftUI
import UIKit

/// Reuse the full chat renderer, including selection, tables, math and media.
struct RoomMarkdownView: View {
    let text: String
    var members: [RoomMention] = []
    var mentionedIDs: [String] = []
    var portraits: [String: UIImage] = [:]
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let hasTags = text.contains("@") || text.contains("＠")
        SelectableMarkdownView(markdown: text, fitBubbleWidth: true, roomMentions: RoomMarkdownMentions(
            members: hasTags ? members : [], ids: mentionedIDs,
            portraits: hasTags ? portraits : [:], dark: scheme == .dark
        ))
    }
}

struct RoomMarkdownMentions: Equatable {
    let members: [RoomMention]
    let ids: [String]
    let portraits: [String: UIImage]
    let dark: Bool

    static let portraitKey = NSAttributedString.Key("PsycheRoomMentionPortrait")

    /// Apply tags to rendered prose, leaving source ranges for links and code
    /// alone. Keep the actual @ character for selection, copy and VoiceOver.
    func decorate(_ body: NSAttributedString) -> NSAttributedString {
        guard !members.isEmpty else { return body }
        let roster = members.filter { ids.isEmpty || ids.contains($0.id) }
        let text = body.string
        let hits = BotMentionBoundary.matches(in: text, members: roster.map(\.rosterMember))
        guard !hits.isEmpty else { return body }
        let result = NSMutableAttributedString(attributedString: body)
        var remaining = ids
        for hit in hits {
            let range = NSRange(hit.range, in: text)
            guard range.length > 1, let id = remaining.first(where: { id in hit.members.contains { $0.id == id } })
                    ?? hit.members.first?.id,
                  let member = roster.first(where: { $0.id == id }) else { continue }
            let attributes = body.attributes(at: range.location, effectiveRange: nil)
            let font = attributes[.font] as? UIFont ?? UIFont.preferredFont(forTextStyle: .body)
            guard attributes[.link] == nil, attributes[.attachment] == nil,
                  !font.fontDescriptor.symbolicTraits.contains(.traitMonoSpace) else { continue }
            remaining.removeAll { $0 == id }
            result.addAttribute(.foregroundColor, value: member.ink(onDark: dark), range: range)
            if let bold = font.fontDescriptor.withSymbolicTraits(font.fontDescriptor.symbolicTraits.union(.traitBold)) {
                result.addAttribute(.font, value: UIFont(descriptor: bold, size: font.pointSize), range: range)
            }
            if let image = portraits[id] {
                let at = NSRange(location: range.location, length: 1)
                result.addAttributes([Self.portraitKey: image, .foregroundColor: UIColor.clear, .kern: 2], range: at)
            }
        }
        return result
    }
}
