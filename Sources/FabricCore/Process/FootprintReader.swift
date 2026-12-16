internal import Synchronization

/// Tracks the peak physical memory of this process for one reporting client (PN 4.4, CR-W13-6).
///
/// The kernel can report a current figure a page above its lifetime maximum. A report must include
/// both that peak and peaks the kernel saw between samples. Each role keeps its own reader for life.
///
/// ```swift
/// let meter = FootprintReader()
/// let bytes = try meter.read().current
/// ```
package final class FootprintReader: Sendable {
    /// Largest accepted sample or kernel peak.
    private let largest = Atomic<UInt64>(0)
    /// A report run rejects a broken zero sample before it can affect the peak.
    private let rejectZero: Bool

    /// Starts a fresh history. The app and test host accept every successful kernel call.
    package init(rejectZero: Bool = false) {
        self.rejectZero = rejectZero
    }

    /// Reads the peak without taking a new sample.
    package var highWater: UInt64 {
        largest.load(ordering: .relaxed)
    }

    /// Samples once, preserving the current figure exactly. Tests supply literal readings.
    package func read(kernel: () throws(FootprintFailure) -> FootprintReading = ProcessKernel.footprint) throws(FootprintFailure) -> FootprintReading {
        let sample = try kernel()
        if rejectZero && sample.current == 0 {
            throw .implausible(current: sample.current, lifetimeMaximum: sample.lifetimeMaximum)
        }
        let peak = largest.max(max(sample.current, sample.lifetimeMaximum), ordering: .relaxed).newValue
        return FootprintReading(current: sample.current, lifetimeMaximum: peak)
    }
}

/// The process's physical memory in bytes, before or after accounting for previous readings.
package struct FootprintReading: Sendable, Equatable {
    /// Physical footprint now (`ri_phys_footprint`).
    package let current: UInt64
    /// The kernel's lifetime maximum, raised to the largest observed footprint by the reader.
    package let lifetimeMaximum: UInt64

    /// The two byte counts from one reading.
    package init(current: UInt64, lifetimeMaximum: UInt64) {
        self.current = current
        self.lifetimeMaximum = lifetimeMaximum
    }
}

/// Why no reading could be reported.
package enum FootprintFailure: Error, Sendable, Equatable {
    /// The kernel call failed with this errno.
    case unreadable(errno: Int32)
    /// The report harness cannot use a zero footprint as a valid sample.
    case implausible(current: UInt64, lifetimeMaximum: UInt64)
}
