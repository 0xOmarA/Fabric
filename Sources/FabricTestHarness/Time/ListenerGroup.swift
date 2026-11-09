/// The listeners of one host that talks to several servers, as one `TimelineListener` (agent access 7.8: an account on
/// each of two servers, each server behind a listener of the host's own).
///
/// A reading is the sum of the members' (their earliest deadline as its deadline), so a settled host's exchanges on the
/// wire equal the requests the group holds for it; every command goes to every member, in order.
package struct ListenerGroup: TimelineListener {
    /// The members, the host's main listener first.
    package let members: [any TimelineListener]

    /// A group of `members`.
    package init(_ members: [any TimelineListener]) {
        self.members = members
    }

    /// The members' readings once each has every open request parked, summed.
    package func parkedReading() async throws(HarnessFailure) -> ListenerReading {
        var readings: [ListenerReading] = []
        for member in members {
            readings.append(try await member.parkedReading())
        }
        return Self.sum(readings)
    }

    /// The members' readings now, summed.
    package func currentReading() async throws(HarnessFailure) -> ListenerReading {
        var readings: [ListenerReading] = []
        for member in members {
            readings.append(try await member.currentReading())
        }
        return Self.sum(readings)
    }

    /// Notes a write at every member.
    package func noteWrite() async throws(HarnessFailure) {
        for member in members {
            try await member.noteWrite()
        }
    }

    /// Moves every member's virtual clock by `duration`.
    package func advanceClock(by duration: Duration) async throws(HarnessFailure) {
        for member in members {
            try await member.advanceClock(by: duration)
        }
    }

    /// Freezes every member.
    package func freeze() async throws(HarnessFailure) {
        for member in members {
            try await member.freeze()
        }
    }

    /// Thaws every member.
    package func thaw() async throws(HarnessFailure) {
        for member in members {
            try await member.thaw()
        }
    }

    /// One reading of `readings`: each count summed, the earliest deadline.
    package static func sum(_ readings: [ListenerReading]) -> ListenerReading {
        ListenerReading(
            open: readings.reduce(0) { $0 + $1.open }, parked: readings.reduce(0) { $0 + $1.parked },
            abandoned: readings.reduce(0) { $0 + $1.abandoned }, received: readings.reduce(0) { $0 + $1.received },
            nextDeadline: readings.compactMap(\.nextDeadline).min())
    }
}
