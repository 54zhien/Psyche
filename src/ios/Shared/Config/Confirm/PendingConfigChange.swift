import Foundation

/// One row in a pending change request.
struct PendingConfigChangeItem: Identifiable {
    let id: String
    /// Label shown on the row.
    let displayName: String
    /// Dot path; shown in fine print.
    let path: String
    /// Old value (humanized, via ConfigValue.displayString).
    let oldDisplay: String
    /// New value (humanized).
    let newDisplay: String
    /// Verb shown in the row (set / add / remove / hide / show / revert).
    let verb: String
    let risk: ConfigRisk
    /// Human-readable description of this row, shown under the raw old → new.
    let readable: ReadableSummary?
    /// Per-row reject toggle, defaults true (allow).
    var isApproved: Bool = true
}

/// A queued CLI request awaiting user confirmation.
final class PendingConfigChange: Identifiable, ObservableObject {
    enum Outcome {
        case pending
        /// Approved subset (each row is approved iff isApproved was true at confirm time).
        case approved(items: [PendingConfigChangeItem])
        case rejected
        case timedOut
    }

    let id: String
    /// Items in this batch.
    @Published var items: [PendingConfigChangeItem]
    /// Free-form caption ("psyche-config models hide …") shown above the row table.
    let caption: String?
    /// Final disposition.
    @Published var outcome: Outcome = .pending

    init(items: [PendingConfigChangeItem], caption: String? = nil) {
        self.id = UUID().uuidString
        self.items = items
        self.caption = caption
    }
}
