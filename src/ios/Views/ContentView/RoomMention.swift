import SwiftUI
import UIKit

/// BloubAvatar is presentation-only. Give just the avatar's bounds an
/// independent hit target so the message keeps its native selection gesture.
struct RoomAvatarMention: ViewModifier {
    let member: BotProfile?
    let insert: (BotProfile?) -> Void

    func body(content: Content) -> some View {
        content.overlay {
            if let member {
                Color.clear
                    .contentShape(Rectangle())
                    .onLongPressGesture(minimumDuration: 0.4, maximumDistance: 10) {
                        UISelectionFeedbackGenerator().selectionChanged()
                        insert(member)
                    }
                    .accessibilityElement()
                    .accessibilityLabel(Text(verbatim: "@\(member.name)"))
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction { insert(member) }
            }
        }
    }
}

/// Small, immutable inputs for portraits. Switching a bot's activity must not
/// re-render every tag in a busy room.
struct RoomMention: Equatable, Identifiable {
    let id: String
    let name: String
    let hex: String
    let shape: BotAvatarShape
    let expression: BotAvatarExpression

    init(_ bot: BotProfile) {
        id = bot.id
        name = bot.name
        hex = bot.flatColor ?? bot.flatShape.avatarHex
        shape = bot.flatShape.olympusShape ?? bot.flatShape
        expression = bot.flatExpression
    }

    var rosterMember: BotRosterMember { BotRosterMember(id: id, name: name) }

    /// Keep the bot hue but lift black on outgoing bubbles and deepen pale
    /// colors on light paper. The portrait itself always uses the exact ink.
    func ink(onDark dark: Bool) -> UIColor {
        let raw = BloubStyle.color(hex)
        let luma = BloubStyle.luminance(of: hex)
        let amount: CGFloat = dark ? (luma < 0.24 ? 0.46 : 0) : (luma > 0.22 ? 0.35 : 0)
        guard amount > 0 else { return raw }
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        raw.getRed(&r, green: &g, blue: &b, alpha: &a)
        let offset: CGFloat = dark ? amount : 0
        return UIColor(red: r * (1 - amount) + offset, green: g * (1 - amount) + offset,
                       blue: b * (1 - amount) + offset, alpha: 1)
    }

    struct PortraitRequest: Equatable {
        let members: [RoomMention]
        let dark: Bool
        let scale: CGFloat
        let typeSize: DynamicTypeSize
    }

    func portrait(dark: Bool, scale: CGFloat, size: CGFloat) async -> UIImage {
        let style = BloubStyle(shape: shape, expression: expression, ink: BloubStyle.color(hex),
                               paper: BloubStyle.paper(for: hex, dark: dark, shape: shape), size: size,
                               scale: scale, border: .clear, width: 0,
                               lightParticles: dark && BloubStyle.isBlack(hex),
                               contrastEdge: BloubStyle.needsContrastEdge(hex, dark: dark))
        return await BloubEngine.Still(style, .idle).load()
    }
}

/// One text attachment per selected member. Editing/backspace treats the whole
/// tag as one character; only its plain @name and member ID leave the editor.
final class RoomMentionAttachment: NSTextAttachment {
    static let caretGap: CGFloat = 5
    static var tagHeight: CGFloat {
        max(36, ceil(UIFont.preferredFont(forTextStyle: .body).lineHeight) + 12)
    }

    let member: RoomMention
    let separateFollowingText: Bool

    init(_ member: RoomMention, portrait: UIImage?, dark: Bool, separateFollowingText: Bool = true) {
        self.separateFollowingText = separateFollowingText
        self.member = member
        super.init(data: nil, ofType: nil)
        let body = UIFont.preferredFont(forTextStyle: .body)
        let ink = dark && BloubStyle.isBlack(member.hex) ? BloubStyle.paper(for: member.hex, dark: true)
                                                        : member.ink(onDark: dark)
        // The inline control rail is 40pt high. TextKit decides when to wrap,
        // independently of the smaller font's line height.
        let height = Self.tagHeight
        let label = NSAttributedString(string: member.name, attributes: [
            .font: UIFont.systemFont(ofSize: body.pointSize, weight: .semibold),
            .foregroundColor: ink
        ])
        let textWidth = min(132, ceil(label.size().width))
        let inset = portrait == nil ? 11 : height + 1
        let size = CGSize(width: inset + textWidth + 11, height: height)
        // The transparent tail belongs to the attachment, not to the text.
        // It keeps the caret clear of the capsule without a second backspace.
        let advance = CGSize(width: size.width + Self.caretGap, height: height)
        image = UIGraphicsImageRenderer(size: advance).image { _ in
            ink.withAlphaComponent(dark ? 0.19 : 0.11).setFill()
            UIBezierPath(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: height / 2).fill()
            portrait?.draw(in: CGRect(x: 3, y: 2, width: height - 4, height: height - 4))
            let rect = CGRect(x: inset, y: (height - label.size().height) / 2,
                              width: textWidth, height: label.size().height)
            label.draw(with: rect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], context: nil)
        }
        bounds = CGRect(x: 0, y: round((body.ascender + body.descender - height) / 2),
                        width: advance.width, height: height)
        accessibilityLabel = "@\(member.name)"
    }

    required init?(coder: NSCoder) { return nil }
}

struct RoomMentionDraft {
    private(set) var content = NSAttributedString(string: "")
    var selection = NSRange(location: 0, length: 0)

    static var attributes: [NSAttributedString.Key: Any] {
        [.font: UIFont.preferredFont(forTextStyle: .body), .foregroundColor: PsycheUIColors.textPrimary]
    }

    /// Attachments need a font attribute too. Without it a tag at the start
    /// of the draft can make UITextView resolve the surrounding font to 12pt.
    private static func attributedTag(_ tag: RoomMentionAttachment) -> NSAttributedString {
        let value = NSMutableAttributedString(attributedString: NSAttributedString(attachment: tag))
        value.addAttributes(attributes, range: NSRange(location: 0, length: value.length))
        return value
    }

    var query: (range: NSRange, text: String)? {
        guard selection.length == 0, let caret = Range(selection, in: content.string)?.lowerBound else { return nil }
        let prefix = content.string[..<caret]
        guard let at = prefix.lastIndex(where: { $0 == "@" || $0 == "＠" }),
              BotMentionBoundary.isMentionBoundary(content.string, at: at) else { return nil }
        let tail = prefix[prefix.index(after: at)...]
        guard !tail.contains(where: { $0.isWhitespace || $0 == "\u{FFFC}" }) else { return nil }
        return (NSRange(at..<caret, in: content.string), String(tail))
    }

    mutating func read(_ value: NSAttributedString, selection: NSRange) {
        content = NSAttributedString(attributedString: value)
        self.selection = selection
    }

    /// A manually typed handle becomes a tag after a delimiter. Leave the
    /// unfinished word editable and leave ambiguous names to the picker.
    mutating func finishTypedMentions(members: [RoomMention], portraits: [String: UIImage], dark: Bool) {
        let text = content.string
        guard selection.length == 0, selection.location <= content.length,
              text.contains("@") || text.contains("＠") else { return }
        let hits = BotMentionBoundary.matches(in: text, members: members.map(\.rosterMember))
        for hit in hits.reversed() {
            let range = NSRange(hit.range, in: text)
            guard NSMaxRange(range) < selection.location, hit.members.count == 1,
                  let id = hit.members.first?.id, let member = members.first(where: { $0.id == id }) else { continue }
            if text[hit.range.upperBound] == " ",
               members.contains(where: { $0.name.hasPrefix(member.name + " ") }) { continue }
            let tag = RoomMentionAttachment(member, portrait: portraits[id], dark: dark, separateFollowingText: false)
            let value = NSMutableAttributedString(attributedString: content)
            value.replaceCharacters(in: range, with: Self.attributedTag(tag))
            content = value
            selection.location -= range.length - 1
        }
    }

    mutating func insert(_ tag: RoomMentionAttachment?) {
        let target = query?.range ?? selection
        let value = NSMutableAttributedString(attributedString: content)
        let item = NSMutableAttributedString(string: "", attributes: Self.attributes)
        let text = content.string
        guard let range = Range(target, in: text) else { return }
        if let before = text[..<range.lowerBound].last, !before.isWhitespace {
            item.append(NSAttributedString(string: " ", attributes: Self.attributes))
        }
        if let tag {
            item.append(Self.attributedTag(tag))
        } else {
            item.append(NSAttributedString(string: "@everyone", attributes: Self.attributes))
        }
        let trailingSpace = text[range.upperBound...].first == " "
        if tag == nil && !trailingSpace { item.append(NSAttributedString(string: " ", attributes: Self.attributes)) }
        value.replaceCharacters(in: target, with: item)
        content = value
        selection = NSRange(location: target.location + item.length + (tag == nil && trailingSpace ? 1 : 0), length: 0)
    }

    static func plain(_ value: NSAttributedString) -> String {
        guard value.string.contains("\u{FFFC}") else { return value.string }
        let string = NSMutableString(string: value.string)
        value.enumerateAttribute(.attachment, in: NSRange(location: 0, length: value.length), options: .reverse) {
            attribute, range, _ in
            guard let tag = attribute as? RoomMentionAttachment else { return }
            let tail = (value.string as NSString).substring(from: NSMaxRange(range))
            let separator = tag.separateFollowingText && tail.first.map { !$0.isWhitespace && !$0.isPunctuation } == true
            string.replaceCharacters(in: range, with: "@\(tag.member.name)" + (separator ? " " : ""))
        }
        return string as String
    }

    /// Keep typed mentions and explicit selections in their original order.
    /// Plain names still follow the room's normal longest-match rules.
    func addressedIDs(members: [RoomMention]) -> [String]? {
        var recipients: [String] = []
        guard content.string.contains("\u{FFFC}") else { return nil }
        let roster = members.map(\.rosterMember)
        content.enumerateAttribute(.attachment, in: NSRange(location: 0, length: content.length)) { attr, range, _ in
            if let tag = attr as? RoomMentionAttachment {
                recipients.append(tag.member.id)
            } else {
                let text = (content.string as NSString).substring(with: range)
                recipients += BotMentionBoundary.extractMentionedBots(in: text, members: roster).map(\.id)
            }
        }
        var seen = Set<String>()
        return recipients.filter { seen.insert($0).inserted }
    }

    var text: String {
        get { Self.plain(content) }
        set {
            // Dictation and voice mode append to the existing plain transcript.
            // Preserve selected member identities when that prefix is unchanged.
            let old = text
            guard newValue != old else { return }
            let value = NSMutableAttributedString(attributedString: content)
            if newValue.hasPrefix(old) {
                value.append(NSAttributedString(string: String(newValue.dropFirst(old.count)), attributes: Self.attributes))
            } else if old.hasPrefix(newValue), content.string.hasSuffix(String(old.dropFirst(newValue.count))) {
                let length = old.utf16.count - newValue.utf16.count
                value.deleteCharacters(in: NSRange(location: value.length - length, length: length))
            } else {
                value.setAttributedString(NSAttributedString(string: newValue, attributes: Self.attributes))
            }
            content = value
            selection = NSRange(location: content.length, length: 0)
        }
    }

    mutating func refreshPortraits(_ portraits: [String: UIImage], dark: Bool) {
        guard content.string.contains("\u{FFFC}") else { return }
        let value = NSMutableAttributedString(attributedString: content)
        content.enumerateAttribute(.attachment, in: NSRange(location: 0, length: content.length)) { attr, range, _ in
            guard let tag = attr as? RoomMentionAttachment else { return }
            let updated = RoomMentionAttachment(tag.member, portrait: portraits[tag.member.id], dark: dark,
                                                separateFollowingText: tag.separateFollowingText)
            value.addAttribute(.attachment, value: updated, range: range)
        }
        content = value
    }
}
