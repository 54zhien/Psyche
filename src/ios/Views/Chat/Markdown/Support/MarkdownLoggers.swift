//
//  MarkdownLoggers.swift
//  Psyche
//

import AVFoundation
import Combine
import CoreText
import Photos
import SwiftUI
import UIKit

let imgLogger = AppLogger(category: "PsycheImage")
let attachLogger = AppLogger(category: "AttachDebug")
/// Deferred responder-chain walks.
let responderLogger = AppLogger(category: "MarkdownResponder")
