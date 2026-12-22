//
//  SelectionTextExpander.swift
//  Psyche
//

import AVFoundation
import Combine
import CoreText
import Photos
import SwiftUI
import UIKit

/// Plain-text form of a rendered markdown range, for Copy, Read Selection and Add to Chat Input.
enum SelectionTextExpander {
    static func expand(_ attr: NSAttributedString, in range: NSRange, includeCode: Bool) -> String {
        guard range.location >= 0, NSMaxRange(range) <= attr.length else {
            return attr.string
        }
        var out = ""
        var afterFence = false
        attr.enumerateAttribute(.attachment, in: range, options: []) { value, subRange, _ in
            if afterFence {
                afterFence = false
                let next = value == nil ? (attr.string as NSString).substring(with: subRange) : ""
                if !next.hasPrefix("\n") { out += "\n" }
            }
            if let table = value as? TableAttachment {
                out += table.plainText()
            } else if let math = value as? MathAttachment {
                if math.isBlock {
                    out += "$$\(math.latex)$$"
                } else {
                    out += "$\(math.latex)$"
                }
            } else if let code = value as? CodeBlockAttachment {
                guard includeCode else { return }
                if !out.isEmpty && !out.hasSuffix("\n") { out += "\n" }
                out += fenced(code.code, language: code.language)
                afterFence = true
            } else if value != nil {
                return
            } else {
                out += (attr.string as NSString).substring(with: subRange)
            }
        }
        return out
            .replacingOccurrences(of: "\u{200B}", with: "")
            .replacingOccurrences(of: "\u{200A}", with: "")
            .replacingOccurrences(of: "\u{FFFC}", with: "")
    }

    /// Fence longer than any backtick run inside the code, so the block cannot be closed early by its own
    /// content.
    static func fenced(_ code: String, language: String?) -> String {
        var longest = 0, run = 0
        for ch in code {
            run = ch == "`" ? run + 1 : 0
            longest = max(longest, run)
        }
        let fence = String(repeating: "`", count: max(3, longest + 1))
        let body = code.hasSuffix("\n") ? code : code + "\n"
        return "\(fence)\(language ?? "")\n\(body)\(fence)"
    }
}
