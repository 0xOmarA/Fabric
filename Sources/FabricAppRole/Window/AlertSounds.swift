internal import AppKit

/// A sound the window plays to answer the user.
package enum AlertSound: Sendable, Equatable {
    /// The system alert sound: a key whose item is hidden or disabled, a rail tab no view answers yet (DESIGN.md 3.29).
    case beep
}

/// Where the window's alert sounds go: the Mac's output device in the shipping app (`SystemAlertSounds`), nowhere in a
/// test or a suite bundle (`SilentAlertSounds`, which records what would have played), so no test makes a sound.
@MainActor
package protocol AlertSounding: AnyObject {
    /// Plays `sound`.
    func play(_ sound: AlertSound)
}

/// The shipping app's alert sounds, through `NSSound`.
package final class SystemAlertSounds: AlertSounding {
    /// The Mac's alert sounds.
    package init() {}

    /// Plays `sound` on the Mac's output device.
    package func play(_ sound: AlertSound) {
        switch sound {
        case .beep: NSSound.beep()
        }
    }
}

/// Alert sounds that play nothing and record what would have played, in order: the sounds of every test composition and
/// of a bundle assembled for a test suite.
package final class SilentAlertSounds: AlertSounding {
    /// The sounds that would have played, in order.
    package private(set) var played: [AlertSound] = []

    /// Nothing played yet.
    package init() {}

    /// Records `sound`.
    package func play(_ sound: AlertSound) {
        played.append(sound)
    }
}
