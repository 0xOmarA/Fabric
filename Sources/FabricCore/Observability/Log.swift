package import os

/// The logging facade: one `Logger` per category, all under one subsystem (backbone 7.1).
///
/// The subsystem is `BuildIdentity.bundleIdentifier`, a generated constant rather than `Bundle.main`, so
/// the app, the agent, the host and tests log under one predicate
/// (`log stream --predicate 'subsystem == "app.fabric.mac"'`). There is no other way to log: `print`,
/// `NSLog`, `os_log` and file loggers are forbidden (lint L4), and secrets and user text cannot be
/// interpolated at all (7.3).
///
/// ```swift
/// Log.sync.info("batch applied: \(count, privacy: .public) rooms")
/// ```
package enum Log {
    /// Process start, first frame (ES, PN).
    package static let launch = logger(for: .launch)
    /// Locks, generations, handover (PN, DC).
    package static let ownership = logger(for: .ownership)
    /// Store open, transactions, health (DC).
    package static let store = logger(for: .store)
    /// Schema steps and data jobs (DC).
    package static let migration = logger(for: .migration)
    /// Sync requests, batches, positions, gaps (DC).
    package static let sync = logger(for: .sync)
    /// Timeline windows, pagination, repair (DC).
    package static let timeline = logger(for: .timeline)
    /// Intents and commands (DC).
    package static let intents = logger(for: .intents)
    /// Olm, Megolm, keys, decryption outcomes (EI).
    package static let crypto = logger(for: .crypto)
    /// Verification and cross-signing (EI).
    package static let verification = logger(for: .verification)
    /// Backup and secret storage (EI).
    package static let backup = logger(for: .backup)
    /// Credentials, login, logout, Keychain (EI).
    package static let identity = logger(for: .identity)
    /// Requests, coordinator, transfers (ES).
    package static let network = logger(for: .network)
    /// Media fetch and decode (ES).
    package static let media = logger(for: .media)
    /// Calls (ES).
    package static let voip = logger(for: .voip)
    /// Search index and queries (DC).
    package static let search = logger(for: .search)
    /// Ledger, poster, health notices (PN).
    package static let notifications = logger(for: .notifications)
    /// Push rule evaluation (PN).
    package static let push = logger(for: .push)
    /// Agent registration, OS events, log export (PN).
    package static let platform = logger(for: .platform)
    /// Views and view models (ES).
    package static let ui = logger(for: .ui)
    /// Agent access: connections, calls, approvals (AA 13).
    package static let agentAccess = logger(for: .agentAccess)

    /// A logger for `category` under Fabric's subsystem.
    package static func logger(for category: LogCategory) -> Logger {
        Logger(subsystem: BuildIdentity.bundleIdentifier, category: category.rawValue)
    }
}

/// Fixed log categories (backbone 7.1). One per area; owners use their own.
package enum LogCategory: String, Sendable, CaseIterable {
    /// Process start, first frame (ES, PN).
    case launch
    /// Locks, generations, handover (PN, DC).
    case ownership
    /// Store open, transactions, health (DC).
    case store
    /// Schema steps and data jobs (DC).
    case migration
    /// Sync requests, batches, positions, gaps (DC).
    case sync
    /// Timeline windows, pagination, repair (DC).
    case timeline
    /// Intents and commands (DC).
    case intents
    /// Olm, Megolm, keys, decryption outcomes (EI).
    case crypto
    /// Verification and cross-signing (EI).
    case verification
    /// Backup and secret storage (EI).
    case backup
    /// Credentials, login, logout, Keychain (EI).
    case identity
    /// Requests, coordinator, transfers (ES).
    case network
    /// Media fetch and decode (ES).
    case media
    /// Calls (ES).
    case voip
    /// Search index and queries (DC).
    case search
    /// Ledger, poster, health notices (PN).
    case notifications
    /// Push rule evaluation (PN).
    case push
    /// Agent registration, OS events, log export (PN).
    case platform
    /// Views and view models (ES).
    case ui
    /// Agent access: connections, calls, approvals (AA 13; appended, CR-W12-50).
    case agentAccess
}
