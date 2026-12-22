//
//  ChatSheetTargets.swift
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

/// Sheet item for "Show in Files" from the downloads panel: opens the file browser rooted at the
/// session workspace and highlights this filename.
struct PsycheFolderBrowseTarget: Identifiable {
    let root: URL
    let folder: URL
    let label: String
    var id: String { folder.path }
}

struct DownloadLocateTarget: Identifiable {
    let filename: String
    var id: String { filename }
}
