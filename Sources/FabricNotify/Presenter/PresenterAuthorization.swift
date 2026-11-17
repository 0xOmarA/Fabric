package import FabricStore

/// The bundle's one notification permission as UserNotifications reports it, the same value for both roles
/// because they share one bundle identifier (PN 1.8.1, F-PN12).
///
/// Read from `notificationSettings()` by `AuthorizationMonitor` and never cached beyond one reconciler pass. The
/// raw value is the code the agent persists as `agent_status.authorization` (PN 1.10.2); an unknown code reads as
/// `corruptRow`, never as a default, because `RowCursor.code` is the one decoder.
///
/// ```swift
/// switch await presenter.authorization().posting {
/// case .allowed: try await presenter.add(request)
/// case .withheld: break   // the row waits, and is rejected once stale (PN 1.8.1)
/// }
/// ```
package enum PresenterAuthorization: Int64, PersistedCode, CaseIterable, Sendable {
    /// `.authorized` or `.provisional`, with alerts or Notification Center enabled.
    case authorized = 1
    /// Authorised, but alerts and Notification Center are both off for Fabric.
    case alertsOff = 2
    /// The user denied it.
    case denied = 3
    /// Never asked, or reset in System Settings.
    case notDetermined = 4

    /// Whether a first present may be given to the operating system: only under `authorized`. Every other state
    /// is a health state of both roles (`notificationsNotAuthorized`), and the rule is enforced by reading the
    /// setting before adds, never by an `add` failure, because macOS completes an add under `denied` without an
    /// error (F-PN32).
    package var posting: PostingPermission {
        switch self {
        case .authorized: .allowed
        case .alertsOff, .denied, .notDetermined: .withheld
        }
    }
}

/// Whether the permission lets the reconciler add a first present (PN 1.8.1); removals and updates of rows the OS
/// already holds need no permission and continue under both.
package enum PostingPermission: Sendable, Equatable {
    /// First presents are added.
    case allowed
    /// First presents wait, and are rejected once stale.
    case withheld
}

/// The answer of a permission request (`requestAuthorization(options: [.alert, .sound])`).
package enum AuthorizationRequestOutcome: Sendable, Equatable {
    /// The user allowed notifications (or had already).
    case granted
    /// The user declined, or had declined before.
    case notGranted
    /// The request itself failed (for example an untrusted signature, F-PN14).
    case failed
    /// The process stopped waiting before the person answered the system's alert (the asking task was cancelled: a
    /// quit, a log out, a restart, a stop of the background part). Nothing was learnt; the next activation asks again.
    case abandoned
}
