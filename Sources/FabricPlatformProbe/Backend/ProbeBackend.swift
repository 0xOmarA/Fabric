internal import Foundation

/// Which code performs the platform calls of a probe role's commands: the wave-0 checks PN-P1 to PN-P6 measured the
/// platform through direct calls (PLAN W0.7), and W10.1's acceptance re-runs the same checks through FabricPlatform's
/// production adapters, which must reproduce what the direct calls recorded.
///
/// A launchd-spawned role gets no argument or environment from the suite, so the suite names the backend in a file of
/// the results folder beside the bundle (`probe-backend`, holding the raw value), which it writes when it assembles
/// the bundle and before any role starts. Its name has no `.json` suffix, so the suite's record reader never sees it.
///
/// ```swift
/// let backend = try ProbeBackend.read(in: recorder.folder)    // .productionAdapters
/// ```
enum ProbeBackend: String, CaseIterable, Equatable, Sendable {
    /// `UNUserNotificationCenter`, `SMAppService`, `NSRunningApplication`, `NSWorkspace` and
    /// `DistributedNotificationCenter` called directly, as the wave-0 checks did.
    case platformCalls = "platform-calls"
    /// `UserNotificationPresenter`, `ServiceManagementRegistration`, `RunningProcessProbe`, `ApplicationLauncher` and
    /// `DistributedProcessSignals` (W10.1).
    case productionAdapters = "production-adapters"
}

extension ProbeBackend {
    /// The file in the results folder that names the backend.
    static let fileName = "probe-backend"

    /// The backend the file in `folder` names; a missing, unreadable or unknown file is an error, never a default, so a
    /// role can never run the other backend than the one the check asked for.
    static func read(in folder: URL) throws(ProbeBackendError) -> ProbeBackend {
        let text: String
        do {
            text = try String(contentsOf: folder.appending(path: fileName), encoding: .utf8)
        } catch {
            throw .unreadable(String(describing: error))
        }
        let name = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let backend = ProbeBackend(rawValue: name) else {
            throw .unknown(name)
        }
        return backend
    }
}

/// Why a role could not tell which backend to use; the process exits with `EX_CONFIG` after a `fault` log.
enum ProbeBackendError: Error, Equatable {
    /// The file is missing or cannot be read; the reason is kept for the log.
    case unreadable(String)
    /// The file names no `ProbeBackend`.
    case unknown(String)
}
