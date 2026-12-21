//
//  OlympusFace.swift
//  Psyche - shared expression vocabulary for the Grok motion runtime.
//
//  The legacy Olympus avatar renderer that originally owned this file has
//  been removed. `OlympusExpression` stays because `OlympusPose` and
//  `OlympusRuntime` (OlympusMotion.swift) carry an expression name in every
//  sampled clip frame, and the generated clips/states tables reference it.
//
//  Foundation only.
//

import Foundation

enum OlympusExpression: String, CaseIterable, Sendable {
    case neutral
    case happy
    case surprised
    case sad
    case sleepy
    case squinted
    case calm
    case inspecting
    case confused

    /// Mirrors the reference recipe aliases (unknown names fall back to neutral).
    static func canonical(_ name: String) -> OlympusExpression {
        switch name {
        case "neutral", "idle": return .neutral
        case "happy", "smile": return .happy
        case "surprised": return .surprised
        case "sad", "thinking": return .sad
        case "sleepy", "sleep": return .sleepy
        case "squinted", "squint": return .squinted
        case "calm": return .calm
        case "inspecting", "strange", "inspect": return .inspecting
        case "confused": return .confused
        case "angry": return .neutral
        default: return .neutral
        }
    }
}
