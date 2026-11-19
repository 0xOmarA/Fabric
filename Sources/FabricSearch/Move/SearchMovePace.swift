/// When the move's next step may run (`docs/research/search-spec-proposal.md#the-search-engine-contract`): never on the main actor (the
/// caller is the account runtime's job), at once on mains power with nobody typing, once the person's last keystroke
/// is 2 s old, and while no search of the account runs; on battery one step a second (the run has rested since its
/// last step); nothing in Low Power Mode or at a serious thermal state, until that changes.
///
/// ```swift
/// switch SearchMovePace.next(SearchMoveConditions(power: .battery, sinceInput: .seconds(30), searching: false), rested: false) {
/// case .now: try await move.step(first: open)
/// case .after(let wait): try await clock.sleep(for: wait)
/// case .held: await conditions.change()
/// }
/// ```
package enum SearchMovePace {
    /// How long after the last keystroke the move waits.
    package static let afterInput = Duration.seconds(2)
    /// The pause between steps on battery.
    package static let onBattery = Duration.seconds(1)

    /// When the next step may run under `conditions`; `rested` says whether the run has waited since its last step.
    package static func next(_ conditions: SearchMoveConditions, rested: Bool) -> SearchMoveTiming {
        switch conditions.power {
        case .lowPower, .thermallyLimited:
            return .held
        case .mains, .battery:
            break
        }
        if conditions.searching {
            return .held
        }
        if let since = conditions.sinceInput, since < afterInput {
            return .after(afterInput - since)
        }
        switch conditions.power {
        case .battery where !rested: return .after(onBattery)
        case .battery, .mains, .lowPower, .thermallyLimited: return .now
        }
    }
}

/// What the move's pace depends on.
package struct SearchMoveConditions: Sendable, Equatable {
    /// The Mac's power.
    package let power: SearchMovePower
    /// How long ago the person last typed or clicked; nil when unknown (the agent's process, which has no window).
    package let sinceInput: Duration?
    /// Whether a search of the account runs now.
    package let searching: Bool

    /// Conditions from their parts.
    package init(power: SearchMovePower, sinceInput: Duration?, searching: Bool) {
        self.power = power
        self.sinceInput = sinceInput
        self.searching = searching
    }
}

/// The Mac's power, as the move reads it.
package enum SearchMovePower: Sendable, Equatable {
    /// On mains power.
    case mains
    /// On battery.
    case battery
    /// Low Power Mode is on.
    case lowPower
    /// The thermal state is serious or critical.
    case thermallyLimited
}

/// When the next step runs.
package enum SearchMoveTiming: Sendable, Equatable {
    /// At once.
    case now
    /// After this long.
    case after(Duration)
    /// Not until the conditions change.
    case held
}
