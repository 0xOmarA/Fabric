package import AppKit

extension RowSwipeKind {
    /// Its fill (DESIGN.md 2.8's swipe actions, 3.4.5): `systemBlue` for Mark as Read and Mark as Unread, `systemIndigo`
    /// for Hide Alerts and Show Alerts, and a solid destructive red for Leave.
    @MainActor
    package var colour: NSColor {
        switch self {
        case .markRead, .markUnread: SystemColour.systemBlue.color
        case .hideAlerts, .showAlerts: SystemColour.systemIndigo.color
        case .leave: SystemColour.systemRed.color
        }
    }

    /// The high-contrast ink used across the solid command backgrounds.
    @MainActor package static let titleInk = NSColor.white
}
