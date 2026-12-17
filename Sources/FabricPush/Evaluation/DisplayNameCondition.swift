internal import Foundation
package import FabricCore
internal import FabricJSON

/// The `contains_display_name` condition, the one place the evaluator reads user text (the user's display
/// name), which is why this file alone is on the reveal allowlist (BB 7.3, lint L5).
enum DisplayNameCondition {
    /// Whether `content.body` contains the user's display name between word boundaries, case-insensitively.
    ///
    /// The display name is text, not a glob, so `*` and `?` in it match only themselves. A missing body or a
    /// known absence of a display name (or an empty one) never matches; an unknown display name leaves the
    /// condition `unknown` only when there is a body to search.
    static func outcome(body: EventProperty, displayName: Knowledge<UserText>) -> ConditionOutcome {
        let text: String? =
            switch body {
            case .value(let view): try? view.string()
            case .string(let text): text
            case .absent: nil
            }
        guard let text else {
            return .noMatch
        }
        switch displayName {
        case .known(let name):
            return DisplayNameMatch(name)?.matches(text) == true ? .match : .noMatch
        case .confirmedAbsent:
            return .noMatch
        case .unknown, .unavailable:
            return .unknown([.displayName])
        }
    }
}

/// A literal display name checked at the same word boundaries as the push condition.
package struct DisplayNameMatch: Sendable {
    /// The compiled literal word pattern.
    private let pattern: GlobPattern
    /// A quick rejection before running the word-boundary matcher.
    private let lowerName: String

    /// Compiles a known, nonempty display name for repeated reads of message bodies.
    package init?(_ name: UserText) {
        let revealed = name.revealForDisplay()
        guard !revealed.isEmpty else {
            return nil
        }
        pattern = GlobPattern(literal: revealed)
        lowerName = revealed.lowercased()
    }

    /// Whether the body names the person between word boundaries.
    package func matches(_ body: String) -> Bool {
        body.lowercased().range(of: lowerName) != nil && pattern.matches(body, mode: .wordBounded)
    }
}
