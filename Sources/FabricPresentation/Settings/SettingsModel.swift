internal import Observation

/// The Settings window's navigation (ES 1.8.11): which pane shows, reached from the menu, from a banner's action or
/// from a `Destination.settings` (the background-delivery fix of a health banner, the notification's settings link).
///
/// The panes themselves are SwiftUI forms of FabricUI over the models of their subsystems (session, security,
/// notifications); this model only remembers where the user is, so a destination that arrives while Settings is
/// closed opens it on the right pane.
///
/// ```swift
/// if case .settings(let pane) = destination { settings.open(pane) }
/// ```
package final class SettingsModel: Observable {
    /// Observation bookkeeping.
    private let registrar = ObservationRegistrar()
    /// The pane shown.
    private var storedPane: SettingsPane
    /// Whether the window is open.
    private var storedPresence = SettingsPresence.closed

    /// Settings showing `pane` when first opened.
    package init(pane: SettingsPane = .accounts) {
        storedPane = pane
    }

    /// The pane shown.
    package var pane: SettingsPane {
        registrar.access(self, keyPath: \.pane)
        return storedPane
    }

    /// Whether the window is open.
    package var presence: SettingsPresence {
        registrar.access(self, keyPath: \.presence)
        return storedPresence
    }

    /// Opens Settings on `pane`.
    package func open(_ pane: SettingsPane) {
        select(pane)
        registrar.withMutation(of: self, keyPath: \.presence) {
            storedPresence = .open
        }
    }

    /// Shows `pane` in the open window.
    package func select(_ pane: SettingsPane) {
        registrar.withMutation(of: self, keyPath: \.pane) {
            storedPane = pane
        }
    }

    /// The window closed.
    package func close() {
        registrar.withMutation(of: self, keyPath: \.presence) {
            storedPresence = .closed
        }
    }
}

/// Whether the Settings window is open.
package enum SettingsPresence: Equatable {
    /// Closed.
    case closed
    /// Open.
    case open
}
