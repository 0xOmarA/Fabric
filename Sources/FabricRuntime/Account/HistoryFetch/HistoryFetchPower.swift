internal import Foundation
internal import IOKit.ps

/// What the history fetch needs to know about power (`docs/research/search-coverage.md` 2.5, decided 2026-11-16).
package protocol HistoryFetchPower: Sendable {
    /// The reading now.
    func reading() -> PowerReading
}

/// The power source and Low Power Mode.
package struct PowerReading: Sendable, Equatable {
    /// Where power comes from.
    package let source: PowerSourceReading
    /// Whether Low Power Mode is on.
    package let lowPowerMode: Bool

    /// A reading from its parts.
    package init(source: PowerSourceReading, lowPowerMode: Bool) {
        self.source = source
        self.lowPowerMode = lowPowerMode
    }
}

/// Where power comes from.
package enum PowerSourceReading: Sendable, Equatable {
    /// A power adapter (or a Mac without a battery).
    case mains
    /// The battery, at this level.
    case battery(BatteryLevel)
}

/// How full the battery is, as far as the fetch's rule needs it.
package enum BatteryLevel: Sendable, Equatable {
    /// At or above half.
    case atLeastHalf
    /// Below half.
    case belowHalf
    /// Not known: treated as at least half until the system warns.
    case unknown
}

/// Why the fetch is paused.
package enum HistoryFetchPauseReason: Sendable, Equatable {
    /// Low Power Mode is on.
    case lowPowerMode
    /// On battery below half.
    case lowBattery
}

/// The fetch's pace for a power reading: four page starts a second on mains, two on battery at or above half; paused
/// below half and in Low Power Mode (the lead's decision of 2026-11-16).
package enum HistoryFetchPace: Sendable, Equatable {
    /// At most one page start per this long.
    case every(Duration)
    /// Not at all.
    case paused(HistoryFetchPauseReason)

    /// The interval between page starts on mains.
    package static let mainsInterval = Duration.milliseconds(250)
    /// The interval between page starts on battery (half pace).
    package static let batteryInterval = Duration.milliseconds(500)

    /// The pace of `reading`.
    package static func of(_ reading: PowerReading) -> HistoryFetchPace {
        if reading.lowPowerMode {
            return .paused(.lowPowerMode)
        }
        switch reading.source {
        case .mains: return .every(mainsInterval)
        case .battery(.belowHalf): return .paused(.lowBattery)
        case .battery(.atLeastHalf), .battery(.unknown): return .every(batteryInterval)
        }
    }
}

/// This Mac's power, from calls that need no unsafe code: Low Power Mode from `ProcessInfo`, the source from IOKit's
/// time-remaining estimate (unlimited on a power adapter), and the level from the system's battery warning (any warning
/// counts as below half; with none the level is unknown, so on battery the fetch runs at half pace). The exact 50% line
/// needs `IOPSCopyPowerSourcesInfo`, whose `Unmanaged` result is unsafe code; that is the lead's to allow.
package struct SystemHistoryFetchPower: HistoryFetchPower {
    /// The system's reading.
    package init() {}

    /// The reading now.
    package func reading() -> PowerReading {
        let source: PowerSourceReading
        if IOPSGetTimeRemainingEstimate() == kIOPSTimeRemainingUnlimited {
            source = .mains
        } else if IOPSGetBatteryWarningLevel() != kIOPSLowBatteryWarningNone {
            source = .battery(.belowHalf)
        } else {
            source = .battery(.unknown)
        }
        return PowerReading(source: source, lowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled)
    }
}
