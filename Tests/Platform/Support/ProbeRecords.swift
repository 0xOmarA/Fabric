import Foundation

/// One observation written by a probe process (the suite's copy of the probe's `ProbeRecord`; the probe is an
/// executable, so the schema is mirrored instead of imported).
struct ProbeRecord: Decodable, Equatable, Sendable {
    /// What was observed.
    let kind: ProbeRecordKind
    /// Which role observed it.
    let role: ProbeRole
    /// The observing process.
    let pid: Int32
    /// The token of the command this record answers, if a command asked for it.
    let token: String?
    /// The observed values by name.
    let values: [String: String]

    /// One value, or a thrown error naming the missing key, so a test fails with the reason instead of a crash.
    func value(_ key: String) throws(PlatformCheckError) -> String {
        guard let value = values[key] else {
            throw .fileFailed("record \(kind) of \(role) pid \(pid) has no \(key): \(values)")
        }
        return value
    }
}

/// What a record observed (mirrors the probe).
enum ProbeRecordKind: String, Decodable, Equatable, Sendable {
    /// A process started.
    case launched
    /// A command was performed.
    case commandResult
    /// A command could not be decoded.
    case commandRefused
    /// A notification response reached the process.
    case notificationResponse
    /// An activator yielded to the running UI role.
    case activatorYielded
    /// The running UI role activated itself.
    case activated
    /// A one-shot probe finished.
    case oneShotResult
    /// The headless role received a reopen or open request from LaunchServices (W0-8).
    case reopened
    /// A process signal another process posted reached this one (PN-P4).
    case signalReceived
    /// The glass probe shell's window became visible (W14.16).
    case glassShellShown
    /// The glass probe shell performed a command.
    case glassShellChanged
    /// The glass probe shell saw the screen locked (at its start, or `com.apple.screenIsLocked` later): its window
    /// cannot show, so the check stops at once instead of waiting for a record that cannot come (W14.16).
    case glassShellLocked
}

/// The role of a probe process (mirrors the probe).
enum ProbeRole: String, Codable, Equatable, Sendable {
    /// The headless role, started by launchd.
    case agent
    /// The UI role, started by LaunchServices.
    case app
    /// A one-shot probe.
    case oneShot
}
