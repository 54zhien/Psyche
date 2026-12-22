//
//  MessageListV3Cells.swift
//  Psyche
//

import SwiftUI
import UIKit
import Combine
import UniformTypeIdentifiers

// MARK: - Per-type Cell Subclasses (enable correct reuse)

final class WholeMessageCellV3: SelfSizingCell {}
final class AssistantHeaderCellV3: SelfSizingCell {}
final class AssistantBlockCellV3: SelfSizingCell {}
final class AssistantFooterCellV3: SelfSizingCell {}
final class ToolGroupCellV3: SelfSizingCell {}
