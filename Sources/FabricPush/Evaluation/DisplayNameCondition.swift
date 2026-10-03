internal import FabricCore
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
            case .identifier, .absent: nil
            }
        guard let text else {
            return .noMatch
        }
        switch displayName {
        case .known(let name):
            let revealed = name.revealForDisplay()
            guard !revealed.isEmpty else {
                return .noMatch
            }
            return GlobPattern(literal: revealed).matches(text, mode: .wordBounded) ? .match : .noMatch
        case .confirmedAbsent:
            return .noMatch
        case .unknown, .unavailable:
            return .unknown([.displayName])
        }
    }
}
