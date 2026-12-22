//
//  LLMProviderError.swift
//  Psyche
//

import AVFoundation
import Combine
import CryptoKit
import Foundation
import ImageIO
import SQLite3
import UIKit
import os.log

enum LLMProviderError: LocalizedError {
    case noCredentials

    var errorDescription: String? {
        switch self {
        case .noCredentials: return "No API credentials available"
        }
    }
}
