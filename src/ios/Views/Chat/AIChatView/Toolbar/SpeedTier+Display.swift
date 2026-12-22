//
//  SpeedTier+Display.swift
//  Psyche
//

import AVFoundation
import AVKit
import Combine
import GameController
import PhotosUI
import QuickLook
import QuickLook
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import WebKit

extension SpeedTier {
    /// Tier name, text only.
    var title: String {
        switch self {
        case .standard: return AppLocalized("Standard")
        case .fast: return AppLocalized("Fast")
        case .ultrafast: return AppLocalized("Ultrafast")
        }
    }

    /// Monochrome SF Symbol for the tier's menu row: speedometer / outline bolt / filled bolt, so Fast and
    /// Ultrafast differ by fill rather than by a count of emoji.
    var symbol: String {
        switch self {
        case .standard: return "speedometer"
        case .fast: return "bolt"
        case .ultrafast: return "bolt.fill"
        }
    }

    /// The "Speed" submenu entry's icon.
    static let entrySymbol = "speedometer"

    /// Navigation-bar badge glyph; nil for Standard (no badge).
    var badgeSymbol: String? {
        self == .standard ? nil : symbol
    }
}
