import CryptoKit
import Foundation
import Security
import UIKit
import os.log

// MARK: - Model Refresh Error

enum ModelRefreshError: LocalizedError {
    case noCredential
    /// `vendorError`: [T-ios-model-refresh-visible] why the provider's own
    /// list could not be used, for the Refresh row.
    case modelsDevNoMatch(warnings: [String], vendorError: String? = nil)

    var errorDescription: String? {
        switch self {
        case .noCredential:
            return "No API key configured for this provider instance."
        case .modelsDevNoMatch(let warnings, _):
            let detail = warnings.isEmpty ? "" : "\n" + warnings.joined(separator: "\n")
            return "Could not fetch models from API or models.dev fallback.\(detail)"
        }
    }
}

// BEGIN ModelRefreshOutcome
/// [T-ios-model-refresh-visible] Where a refreshed model list came from.
/// Mirrors Android `ModelRefreshOutcome.Source`.
enum ModelRefreshSource: String {
    /// The provider's own /models answer.
    case vendor
    /// The provider type's compiled-in list.
    case builtIn = "built-in"
    /// The public models.dev catalog, matched by base URL.
    case modelsDev = "models.dev"
    /// Nothing usable came back: the list from before was left as it was.
    case kept

    /// From `ModelFetchResult.source` ("api" / "models.dev" / "built-in").
    init(fetchSource: String) {
        switch fetchSource {
        case "api": self = .vendor
        case "models.dev": self = .modelsDev
        default: self = .builtIn
        }
    }
}

/// What one `replaceEntries` did to an instance's list.
struct ModelListDiff: Equatable {
    /// Models in the list that was applied (for `.kept`: entries left in place).
    var total = 0
    /// Ids that were not in the list before.
    var added = 0
    /// Entries deleted now: unlisted for longer than the grace window.
    var removed = 0
    /// Entries the provider no longer lists, kept (marked "Not listed by
    /// provider") until the grace window runs out.
    var unlisted = 0
}

/// The result of one model-list refresh, for the Refresh row, the log and
/// the `provider.models.refresh` debug RPC.
struct ModelRefreshOutcome: Equatable {
    let source: ModelRefreshSource
    let diff: ModelListDiff
    /// "HTTP <code>: <provider message>", "the response is not a model list:
    /// …", "the provider listed no models", "could not read the model list:
    /// …", "no API key is set for this provider"; nil when the provider's own
    /// list was used.
    let vendorError: String?

    var logLine: String {
        "source=\(source.rawValue) total=\(diff.total) added=\(diff.added) removed=\(diff.removed) unlisted=\(diff.unlisted)"
            + (vendorError.map { " vendorError=\($0)" } ?? "")
    }
}

/// Which list replaces the provider's own when that one failed or was empty.
enum ModelRefreshFallback {
    /// - vendorThrew: the /models call failed (as opposed to answering with
    ///   an empty list).
    /// - isThirdParty: a custom base URL that is not an official host.
    static func decide(vendorThrew: Bool, isThirdParty: Bool, catalogCount: Int, builtInCount: Int) -> ModelRefreshSource {
        // An unreachable relay keeps what it had: its models are its own, and
        // neither the catalog nor the built-in GPT list describes them.
        if vendorThrew && isThirdParty { return .kept }
        if catalogCount > 0 { return .modelsDev }
        if !isThirdParty && builtInCount > 0 { return .builtIn }
        return .kept
    }
}
