internal import Synchronization

/// The bytes one kind of bounded buffer holds now and at most (backbone 6.4, CR-W13-27): a transfer's chunk window, a
/// key export reader's pieces, a sync segment. A streaming check runs the same work at two sizes and asserts an equal
/// `peak`, which proves the buffer is bounded by its window and not by the input, with no footprint reading.
///
/// It is metered at chunk granularity (one lock per hold and per release), so it ships in release builds. A meter
/// belongs to the census that made it (`ResourceCensus.heldBytes(_:)`); two censuses never share one.
///
/// ```swift
/// let window = census.heldBytes(CensusName("media.transferWindow"))
/// window.hold(chunk.count)
/// defer { window.release(chunk.count) }
/// ```
package final class HeldBytes: Sendable {
    /// What the meter measures, as the census lists it.
    package let name: CensusName
    /// The current and peak bytes and the faults.
    private let state = Mutex(HeldState())

    /// A meter holding nothing; only a census makes one, so every meter is listed in exactly one census.
    init(name: CensusName) {
        self.name = name
    }

    /// The bytes, the peak and the faults now, read together.
    package var reading: HeldReading {
        state.withLock { HeldReading(current: $0.current, peak: $0.peak, imbalances: $0.imbalances) }
    }

    /// The bytes held now.
    package var current: Int {
        state.withLock(\.current)
    }

    /// The most bytes held at once since the meter was made or since the last `resetPeak()`.
    package var peak: Int {
        state.withLock(\.peak)
    }

    /// `bytes` more are held. A negative amount, or one that would overflow, changes nothing and records an imbalance.
    package func hold(_ bytes: Int) {
        state.withLock { state in
            guard bytes >= 0 else {
                state.imbalances &+= 1
                return
            }
            let raised = state.current.addingReportingOverflow(bytes)
            guard !raised.overflow else {
                state.imbalances &+= 1
                return
            }
            state.current = raised.partialValue
            state.peak = max(state.peak, raised.partialValue)
        }
    }

    /// `bytes` are no longer held. A negative amount changes nothing and a release of more than is held leaves zero;
    /// both record an imbalance, so a double release cannot cancel out a buffer kept elsewhere.
    package func release(_ bytes: Int) {
        state.withLock { state in
            guard bytes >= 0, bytes <= state.current else {
                state.imbalances &+= 1
                if bytes >= 0 {
                    state.current = 0
                }
                return
            }
            state.current &-= bytes
        }
    }

    /// Starts a new high-water mark at the bytes held now: a test resets after warm-up so the peak it reads is the
    /// measured phase's alone.
    package func resetPeak() {
        state.withLock { $0.peak = $0.current }
    }
}

/// The amount one owner holds in a `HeldBytes` meter, set as a whole and released when the owner goes (backbone 6.4,
/// CR-W13-70): for a value-type owner (a cursor, a ranker) that has no deinit of its own, so its copies share one holding
/// and the meter returns to where it was when the last copy is gone, even when the owner is dropped halfway.
///
/// ```swift
/// private let portion = HeldAmount(in: census.heldBytes(CensusName("sync.toDevicePortions")))
/// portion.holds(unit.toDevice.count)   // replaces what it held before
/// ```
package final class HeldAmount: Sendable {
    /// The meter.
    private let meter: HeldBytes
    /// The amount held now.
    private let held = Mutex(0)

    /// Holding nothing in `meter`.
    package init(in meter: HeldBytes) {
        self.meter = meter
    }

    /// Now holds `amount` instead of what it held before: the meter moves by the difference.
    package func holds(_ amount: Int) {
        held.withLock { held in
            if amount > held {
                meter.hold(amount &- held)
            } else if amount < held {
                meter.release(held &- amount)
            }
            held = amount
        }
    }

    /// The owner is gone with what it held.
    deinit {
        meter.release(held.withLock { $0 })
    }
}

/// What a `HeldBytes` meter read at one moment (backbone 6.4).
package struct HeldReading: Sendable, Equatable {
    /// The bytes held.
    package let current: Int
    /// The most bytes held at once since the meter was made or its peak was reset.
    package let peak: Int
    /// Negative amounts, overflowing holds and releases of more than was held.
    package let imbalances: Int

    /// A reading of these values: what a meter reports, and what a test expects it to report.
    package init(current: Int, peak: Int, imbalances: Int) {
        self.current = current
        self.peak = peak
        self.imbalances = imbalances
    }
}

/// The meter's mutable state.
private struct HeldState {
    /// The bytes held.
    var current = 0
    /// The high-water mark.
    var peak = 0
    /// Faults recorded.
    var imbalances = 0
}
