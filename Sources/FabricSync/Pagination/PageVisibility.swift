internal import FabricCore
internal import FabricJSON
internal import FabricProtocol

/// Whether a placed event becomes its own row in a main timeline view, which is what a `visibleGap` demand
/// counts (DC 7.4 "Visible items, not events", 7.8).
///
/// Reactions, edits, redactions, thread replies and call negotiation never render as rows of their own (they
/// change another row or live in a thread view), so a page full of them must not satisfy a scroll that asked
/// for history: the demand keeps paging until enough rows that render were added or its budget ends
/// (timeline mode 7, PERF-08). Everything else counts, including state events and undecryptable messages,
/// which render as rows.
///
/// ```swift
/// let added = placed.filter(PageVisibility.rendersAsRow).count
/// ```
enum PageVisibility {
    /// Whether `event` renders as a row of its own in main.
    static func rendersAsRow(_ event: TimelineEvent) -> Bool {
        guard !hiddenTypes.contains(event.type.rawValue) else {
            return false
        }
        guard let relation = event.content.view[JSONKey("m.relates_to")], let relates = try? RelatesToContent(json: relation),
            let type = relates.relationType
        else {
            return true
        }
        switch type {
        case .annotation, .replace, .thread: return false
        case .reference, .unknown: return true
        }
    }

    /// Event types that never render as a row of their own (also the types a jump to date never centres, DC 9.9).
    static let hiddenTypes: Set<String> = [
        "m.reaction", "m.room.redaction", "m.call.candidates", "m.call.select_answer", "m.call.negotiate",
    ]
}
