internal import Foundation
internal import Observation

/// The user's locale, calendar and time zone as presentation formats with them, refreshed when the system time
/// zone, the locale or the calendar day changes (ES 1.8.13, I18N-07).
///
/// Models read `formatter` when they build (it is a `Sendable` value, so builders off the main actor use exactly
/// it) and observe `revision`, which moves at every change, to rebuild what shows dates.
///
/// ```swift
/// let clock = ClockSettings()
/// let formatter = clock.formatter      // pass into a builder
/// ```
package final class ClockSettings: Observable {
    /// Observation bookkeeping.
    private let registrar = ObservationRegistrar()
    /// The notification listeners.
    private let tasks = ModelTasks()
    /// The formatter of the current settings.
    private var storedFormatter = TimeFormatter.current
    /// Moves at every change.
    private var storedRevision: UInt64 = 0

    /// Settings that follow the system's changes.
    package init() {
        for name in [Notification.Name.NSSystemTimeZoneDidChange, NSLocale.currentLocaleDidChangeNotification, .NSCalendarDayChanged] {
            let changes = NotificationCenter.default.notifications(named: name).map { _ in () }
            tasks.spawn { [weak self] in
                for await _ in changes {
                    self?.refresh()
                }
            }
        }
    }

    /// The formatter of the current settings.
    package var formatter: TimeFormatter {
        registrar.access(self, keyPath: \.formatter)
        return storedFormatter
    }

    /// A number that moves whenever the settings change.
    package var revision: UInt64 {
        registrar.access(self, keyPath: \.revision)
        return storedRevision
    }

    /// Re-reads the settings and moves the revision.
    package func refresh() {
        registrar.withMutation(of: self, keyPath: \.formatter) {
            storedFormatter = TimeFormatter(calendar: .autoupdatingCurrent, locale: .autoupdatingCurrent)
        }
        registrar.withMutation(of: self, keyPath: \.revision) {
            storedRevision &+= 1
        }
    }
}
