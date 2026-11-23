package import Foundation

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
    /// Not known: paced as the battery at an unknown level.
    case unknown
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
    /// Less free space on the account's volume than `HistoryFetch.diskFloor`.
    case diskAlmostFull
    /// A limited connection (Low Data Mode, or an expensive path such as a phone's hotspot): every conversation's recent
    /// messages are fetched, older history waits.
    case limitedConnection
}

/// What the network costs, as the history sync reads it.
package enum NetworkCost: Sendable, Equatable {
    /// An ordinary connection.
    case normal
    /// Low Data Mode (`NWPath.isConstrained`) or an expensive path (`NWPath.isExpensive`: cellular, a phone's hotspot).
    case limited
}

/// The network's cost now, for the history sync's limited-connection rule.
package protocol HistoryFetchNetwork: Sendable {
    /// The cost now.
    func cost() -> NetworkCost
}

/// A network that is never limited: tests and processes without a path monitor.
package struct UnlimitedHistoryFetchNetwork: HistoryFetchNetwork {
    /// One.
    package init() {}

    /// Always normal.
    package func cost() -> NetworkCost {
        .normal
    }
}

/// Free space where the account's store lives, as the history sync's disk floor reads it.
package protocol HistoryFetchDisk: Sendable {
    /// Bytes free for important use on the volume; nil when it cannot be read (the sync then runs).
    func freeBytes() -> Int64?
}

/// The volume of a folder, read through `URLResourceValues.volumeAvailableCapacityForImportantUsage` (what the system
/// would free for an app the person is using, purgeable space included).
package struct SystemHistoryFetchDisk: HistoryFetchDisk {
    /// A folder on the volume.
    private let folder: URL

    /// The volume of `folder`.
    package init(folder: URL) {
        self.folder = folder
    }

    /// The free bytes now.
    package func freeBytes() -> Int64? {
        try? folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage
    }
}

/// The fetch's pace for a power reading: at most ten page starts a second on mains, five on battery at or above half
/// (with three pages in flight the store's writer, not this cap, sets the pace); paused below half and in Low Power Mode
/// (the lead's decision of 2026-11-16).
package enum HistoryFetchPace: Sendable, Equatable {
    /// At most one page start per this long.
    case every(Duration)
    /// Not at all.
    case paused(HistoryFetchPauseReason)

    /// The interval between page starts on mains.
    package static let mainsInterval = Duration.milliseconds(100)
    /// The interval between page starts on battery (half pace).
    package static let batteryInterval = Duration.milliseconds(200)

    /// The pace of `reading`.
    package static func of(_ reading: PowerReading) -> HistoryFetchPace {
        if reading.lowPowerMode {
            return .paused(.lowPowerMode)
        }
        switch reading.source {
        case .mains: return .every(mainsInterval)
        case .battery(.belowHalf): return .paused(.lowBattery)
        case .battery(.atLeastHalf), .battery(.unknown), .unknown: return .every(batteryInterval)
        }
    }
}

/// This Mac's power as FabricRuntime may read it: Low Power Mode from `ProcessInfo`, and the source as unknown, so the
/// fetch always runs at the battery's half pace. The power source and the battery's level need IOKit
/// (`IOPSGetTimeRemainingEstimate`, `IOPSCopyPowerSourcesInfo`), which no target may import yet (BB 1.1, lint L1); with
/// it, mains would run at full pace and a battery below half would pause the fetch.
package struct SystemHistoryFetchPower: HistoryFetchPower {
    /// The system's reading.
    package init() {}

    /// The reading now.
    package func reading() -> PowerReading {
        PowerReading(source: .unknown, lowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled)
    }
}
