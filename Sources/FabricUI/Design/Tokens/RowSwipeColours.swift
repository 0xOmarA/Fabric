package import AppKit

extension RowSwipeKind {
    /// Its fill (DESIGN.md 2.8's swipe actions, 3.4.5): `systemBlue` for Mark as Read and Mark as Unread, `systemIndigo`
    /// for Hide Alerts and Show Alerts; Leave takes the destructive style's own.
    @MainActor
    package var colour: NSColor? {
        switch self {
        case .markRead, .markUnread: SystemColour.systemBlue.color
        case .hideAlerts, .showAlerts: SystemColour.systemIndigo.color
        case .leave: nil
        }
    }
}
