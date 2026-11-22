package import AppKit

/// The Core Animation media clock, the library's clock adapter (BB 1.7, lint L18): the time base an animation added now
/// starts on. A component reads it only to place a running animation of its own on that animation's curve, never to
/// decide anything else; tests pass their own instants instead.
package enum MediaClock {
    /// The media clock's current reading, in seconds.
    package static func now() -> CFTimeInterval {
        CACurrentMediaTime()
    }
}
