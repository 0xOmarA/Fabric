package import AppKit

/// The mouse buttons' presses and releases this process took off its event queue, counted only in a test copy whose
/// in-app driver listens (`SuiteDriverListener.start`). The acceptance driver reads them after every click it sends
/// (`axdrive clicks`), so a press or a release the system never delivered fails as the driver's, never as a fault of the
/// app (DECISIONS.md, "Clicks in window checks"). They are counted where the application takes events off its queue
/// (`FabricApplication.nextEvent`), so a release a control's own tracking loop takes counts as well; an event monitor
/// would miss it.
@MainActor
package enum SuiteClicks {
    /// The presses and releases counted so far.
    package struct Counts: Equatable, Sendable {
        /// Left presses.
        package var leftDown = 0
        /// Left releases.
        package var leftUp = 0
        /// Right presses.
        package var rightDown = 0
        /// Right releases.
        package var rightUp = 0

        /// The driver's line: `left-down N left-up N right-down N right-up N`.
        package var line: String {
            "left-down \(leftDown) left-up \(leftUp) right-down \(rightDown) right-up \(rightUp)\n"
        }
    }

    /// Whether this process counts: only once a test copy's in-app driver started.
    package private(set) static var counting = false

    /// The counts.
    package private(set) static var counts = Counts()

    /// Starts counting (the in-app driver's listener, in a test copy only).
    package static func start() {
        counting = true
    }

    /// Counts `event` if it is a press or a release of the left or right button and counting started.
    package static func count(_ event: NSEvent) {
        guard counting else {
            return
        }
        switch event.type {
        case .leftMouseDown: counts.leftDown += 1
        case .leftMouseUp: counts.leftUp += 1
        case .rightMouseDown: counts.rightDown += 1
        case .rightMouseUp: counts.rightUp += 1
        default: break
        }
    }
}
