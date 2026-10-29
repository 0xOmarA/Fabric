package import FabricCore
internal import FabricJSON

/// The malformed timeline items (`Decoded.malformed`, backbone 8.2) of one room's or one unit's sync timelines, counted
/// so the unit can write one `error` line for them (backbone 7.1, DC 6.4 "Item isolation"; PN-S15).
///
/// The line is written after the unit's transaction committed, never inside its body: a body that logged would log
/// again for every attempt that rolled back and was applied again, and would log events that were never stored.
///
/// A malformed item never fails its batch or its room, so without this count a server that sends broken events would
/// leave no trace in the owner's log. The count is per unit, not per event: a hostile batch of thousands of broken
/// events writes one line, never pushing the lines around a real fault out of the unified log (attack R1-P17).
///
/// ```swift
/// var items = MalformedTimelineItems()
/// items.record(error.failure, as: .keptInert)
/// items.add(otherRoom)
/// // after the unit committed:
/// items.report(trace: response.trace, to: parts.observer, log: parts.log)
/// ```
package struct MalformedTimelineItems: Sendable, Equatable {
    /// Malformed events whose identity still read, kept inert with their bytes (they render as unsupported).
    package private(set) var keptInert = 0
    /// Malformed items with no readable identity, or repeating one already kept: they have no slot and are dropped.
    package private(set) var dropped = 0
    /// The count of each reason the decoder gave.
    package private(set) var reasons: [MalformedItemReason: Int] = [:]

    /// No malformed item.
    package init() {}

    /// Whether no item was malformed, so the unit writes no line.
    package var isEmpty: Bool {
        keptInert == 0 && dropped == 0
    }

    /// The reasons with their counts, in the order of `MalformedItemReason`'s cases, for the log line: only case
    /// names and counts, so the whole text is public (backbone 7.2).
    var reasonSummary: String {
        MalformedItemReason.allCases.compactMap { reason in reasons[reason].map { "\(reason.rawValue)=\($0)" } }.joined(separator: " ")
    }

    /// The text of the committed unit's one `error` line (backbone 7.1: a per-unit count, never a line per event;
    /// PN-S15). Only counts, reason names and the trace are in it, all public (backbone 7.2); `trace` is the request's
    /// (backbone 7.4), so the line correlates with the request's network line and the commit's origin.
    package func line(trace: TraceID) -> String {
        "malformed timeline events: \(keptInert) kept inert, \(dropped) dropped (\(reasonSummary)), trace \(trace.description)"
    }

    /// Reports the committed unit's malformed items, nothing when none was malformed: one line to `log` and one report
    /// to `observer`. Called only after the unit's transaction committed, so each committed unit reports once however
    /// many attempts rolled back before it.
    func report(trace: TraceID, to observer: any SyncObserver, log: SyncLogSink) {
        guard !isEmpty else {
            return
        }
        log.write(.malformedTimeline(self, trace: trace))
        observer.malformedTimeline(self, trace: trace)
    }

    /// Records one malformed item refused for `failure`, kept or dropped as `disposition` says.
    mutating func record(_ failure: JSONDecodingFailure, as disposition: MalformedItemDisposition) {
        switch disposition {
        case .keptInert: keptInert = keptInert.addingClamped(1)
        case .dropped: dropped = dropped.addingClamped(1)
        }
        let reason = MalformedItemReason(failure)
        reasons[reason] = (reasons[reason] ?? 0).addingClamped(1)
    }

    /// Adds `other`'s counts, as a unit sums its rooms.
    mutating func add(_ other: MalformedTimelineItems) {
        keptInert = keptInert.addingClamped(other.keptInert)
        dropped = dropped.addingClamped(other.dropped)
        reasons.merge(other.reasons) { $0.addingClamped($1) }
    }
}

/// What became of one malformed item.
enum MalformedItemDisposition {
    /// Its identity read: it is placed inert with its bytes.
    case keptInert
    /// It has no slot: it is counted and dropped.
    case dropped
}

/// Why the decoder refused an item: `JSONDecodingFailure`'s cases without their payloads, which may carry server text
/// and so are never logged (backbone 7.2).
package enum MalformedItemReason: String, Sendable, CaseIterable, Hashable {
    /// A required key is absent.
    case missingKey
    /// A value has another JSON type (content that is not an object, for one).
    case typeMismatch
    /// A number text outside the JSON grammar.
    case invalidNumber
    /// A number that does not fit its integer type.
    case numberOutOfRange
    /// Nesting deeper than the decoder's limit.
    case depthLimitExceeded
    /// A higher-level rule failed, such as an identifier grammar.
    case constraint
    /// A known envelope of a type the decoder does not model.
    case unrecognized

    /// The reason of `failure`.
    init(_ failure: JSONDecodingFailure) {
        switch failure {
        case .missingKey: self = .missingKey
        case .typeMismatch: self = .typeMismatch
        case .invalidNumber: self = .invalidNumber
        case .numberOutOfRange: self = .numberOutOfRange
        case .depthLimitExceeded: self = .depthLimitExceeded
        case .constraint: self = .constraint
        case .unrecognized: self = .unrecognized
        }
    }
}

/// Saturating addition: a count never traps (PLAN 0, no trapping arithmetic).
extension Int {
    /// `self + other`, held at `Int.max` instead of overflowing.
    fileprivate func addingClamped(_ other: Int) -> Int {
        let (sum, overflow) = addingReportingOverflow(other)
        return overflow ? Int.max : sum
    }
}
