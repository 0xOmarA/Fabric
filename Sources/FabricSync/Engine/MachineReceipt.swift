package import FabricCore

/// When a sync response was received, on the machine's continuous clock since boot, with the boot session it belongs
/// to (backbone 2.3, BB CR-W13-4): stored with the position the response produced (`sync_position.received_boot`,
/// `received_ns`), so the next response from that position has an observation window whichever process receives it.
///
/// The continuous clock (`mach_continuous_time`, which `ContinuousClock` reads) is one clock for every process of the
/// machine and counts sleep, so the time from the receipt of the response that produced `since` to the receipt of the
/// response to `since` bounds how long any event of the later response waited at the homeserver, as the window of one
/// engine instance does. Only a reboot restarts the clock; a different boot session (or a receipt ahead of now, which
/// a test host's jumped clock produces) leaves the window `unobserved`.
///
/// Without it every owner change (a handover, a crash, a relaunch) gave `unobserved`, and the first response's events
/// were live only by their `unsigned.age`, which a server may leave out: on such a server a handover put every event
/// under the catch-up limits (W13.1's `spec-minimum` sweep, PN-S3, PN-S4, PN-S43).
package struct MachineReceipt: Sendable, Hashable {
    /// The 16 bytes of `kern.bootsessionuuid` when the response was received.
    package let bootSession: [UInt8]
    /// The machine's continuous clock since boot at the receipt, in nanoseconds (`received_ns`).
    package let nanoseconds: Int64

    /// A receipt from its parts.
    package init(bootSession: [UInt8], nanoseconds: Int64) {
        self.bootSession = bootSession
        self.nanoseconds = nanoseconds
    }

    /// The window from this receipt to a `later` one: continuous with their distance when both are of one boot
    /// session and `later` is not earlier, else `unobserved`.
    package func window(to later: MachineReceipt) -> ObservationWindow {
        let span = later.nanoseconds.subtractingReportingOverflow(nanoseconds)
        guard bootSession == later.bootSession, !span.overflow, span.partialValue >= 0 else {
            return .unobserved
        }
        return .continuous(span: .nanoseconds(span.partialValue))
    }
}

/// Whether a receipt was stamped with the machine's clock.
package enum ReceiptStamp: Sendable, Hashable {
    /// Stamped.
    case machine(MachineReceipt)
    /// Not stamped: the boot session could not be read, or the position was written without a receipt (a continuity
    /// loss, a store written before the stamp existed).
    case unstamped
}

/// Stamps receipt instants with the machine's continuous clock and boot session (`MachineReceipt`).
///
/// Production stamps with `system`, which reads the machine's raw monotonic clock. A host or a test on a manual clock
/// stamps with `manual`: the receipt is the shared epoch plus the manual clock's distance from its origin, so the hosts
/// of one test, which share the epoch and advance together, stamp receipts that compare across processes exactly as
/// the machine's clock makes them compare in production (backbone 2.3, CR-W13-37).
///
/// ```swift
/// let machine = MachineClock.system(bootSession: try host.bootSession().bytes)
/// let stamp = machine.stamp(received.receivedAt)
/// let manual = MachineClock.manual(epoch: MachineEpoch(nanosecondsSinceBoot: 5_000_000_000, origin: time.continuousNow), bootSession: boot)
/// ```
package struct MachineClock: Sendable {
    /// The stamp of an instant.
    private let stamping: @Sendable (ContinuousClock.Instant) -> ReceiptStamp

    /// A clock over a stamping function (tests).
    package init(_ stamping: @escaping @Sendable (ContinuousClock.Instant) -> ReceiptStamp) {
        self.stamping = stamping
    }

    /// No stamps: every owner change starts `unobserved`.
    package static let unavailable = MachineClock { _ in .unstamped }

    /// The system's continuous clock in the boot session `bootSession`. An instant is converted by its distance from
    /// the system's continuous instant read next to the machine clock (`MachineInstant`), so an instant of a host clock
    /// that was jumped ahead (`TimeSource.continuousNow`) stays ahead by the jump.
    package static func system(bootSession: [UInt8]) -> MachineClock {
        MachineClock { instant in
            let reading = MachineInstant.now()
            return stamp(instant, from: reading.continuous, at: reading.nanosecondsSinceBoot, bootSession: bootSession)
        }
    }

    /// A manual clock's receipts in the boot session `bootSession`: `epoch`'s machine reading plus the instant's
    /// distance from `epoch.origin`, the manual clock's instant when the epoch was taken. Nothing real is read, so the
    /// stamps move only when the test moves the clock.
    package static func manual(epoch: MachineEpoch, bootSession: [UInt8]) -> MachineClock {
        MachineClock { instant in
            stamp(instant, from: epoch.origin, at: epoch.nanosecondsSinceBoot, bootSession: bootSession)
        }
    }

    /// The stamp of `instant`.
    package func stamp(_ instant: ContinuousClock.Instant) -> ReceiptStamp {
        stamping(instant)
    }

    /// `base` nanoseconds since boot shifted by the distance from `reference` to `instant`; `unstamped` when the sum
    /// leaves the 64-bit range.
    private static func stamp(
        _ instant: ContinuousClock.Instant, from reference: ContinuousClock.Instant, at base: Int64, bootSession: [UInt8]
    ) -> ReceiptStamp {
        let offset = reference.duration(to: instant).components
        let whole = offset.seconds.multipliedReportingOverflow(by: 1_000_000_000)
        let fraction = offset.attoseconds / 1_000_000_000
        let shift = whole.partialValue.addingReportingOverflow(fraction)
        let total = base.addingReportingOverflow(shift.partialValue)
        guard !whole.overflow, !shift.overflow, !total.overflow else {
            return .unstamped
        }
        return .machine(MachineReceipt(bootSession: bootSession, nanoseconds: total.partialValue))
    }
}

/// Where a manual clock's receipts start (`MachineClock.manual`): the machine reading the hosts of one test share, and
/// the instant of this process's manual clock that it stands for.
package struct MachineEpoch: Sendable, Hashable {
    /// The machine clock's reading, in nanoseconds since boot, at `origin`.
    package let nanosecondsSinceBoot: Int64
    /// The manual clock's instant (`TimeSource.continuousNow`) when the epoch was taken.
    package let origin: ContinuousClock.Instant

    /// An epoch of `nanosecondsSinceBoot` at `origin`.
    package init(nanosecondsSinceBoot: Int64, origin: ContinuousClock.Instant) {
        self.nanosecondsSinceBoot = nanosecondsSinceBoot
        self.origin = origin
    }
}
