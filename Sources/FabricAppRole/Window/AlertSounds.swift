internal import AppKit
package import FabricCallMedia
internal import FabricCore
internal import os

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

/// The shipping app's alert sounds, through `NSSound`, behind the process's device gate (`SystemDeviceGate`, ES 1.6.6,
/// E5): only the shipping app plays them. Built in a test process or a suite bundle (a composition handed the shipping
/// app's `AppDevices.system`, say through `AppLaunchOptions.production`), it plays nothing, records each sound it
/// refused and logs a fault, so no test reaches the Mac's speakers whichever devices it was given.
package final class SystemAlertSounds: AlertSounding {
    /// Whether this process may play to the Mac's output device, read once from the process's main bundle.
    package let devices: SystemDeviceGate
    /// The sounds refused because this process is not the shipping app, in order.
    package private(set) var refused: [AlertSound] = []
    /// Where an allowed sound goes: `NSSound`'s system alert sound.
    private let output: (AlertSound) -> Void

    /// The Mac's alert sounds, if this process is the shipping app.
    package convenience init() {
        self.init { sound in
            switch sound {
            case .beep: NSSound.beep()
            }
        }
    }

    /// Alert sounds that go to `output` once the gate allows them; a test hands a recording output to watch the gate.
    init(output: @escaping (AlertSound) -> Void) {
        devices = SystemDeviceGate.standing(of: .main)
        self.output = output
    }

    /// Plays `sound` on the Mac's output device in the shipping app; anywhere else records it as refused.
    package func play(_ sound: AlertSound) {
        guard devices == .allowed else {
            refused.append(sound)
            Log.ui.fault("an alert sound for the Mac's speakers was refused: this process is not the shipping app")
            return
        }
        output(sound)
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
