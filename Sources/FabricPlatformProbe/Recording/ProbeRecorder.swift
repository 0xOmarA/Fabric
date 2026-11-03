internal import FabricCore
internal import Foundation
internal import os

/// Writes the probe's observations where the `platform` suite reads them: one JSON file per record in the
/// results folder beside the bundle (`<bundle parent>/<bundle name>.results/`).
///
/// A launchd-spawned process gets no arguments or environment from the test, so the folder is derived from the
/// bundle location, which the suite chooses. One file per record, written atomically, means processes never
/// interleave and a reader never sees half a record. The records are test data, not logs: every record is also
/// logged at `notice` on `Log.platform` with public, non-user values only.
struct ProbeRecorder: Sendable {
    /// The results folder.
    let folder: URL
    /// The role of the recording process, written into every record.
    let role: ProbeRole

    /// A recorder for the process running from the bundle at `bundleURL`.
    init(bundleURL: URL, role: ProbeRole) {
        let name = bundleURL.deletingPathExtension().lastPathComponent
        self.folder = bundleURL.deletingLastPathComponent()
            .appending(path: "\(name).results", directoryHint: .isDirectory)
        self.role = role
    }

    /// Writes one record. A failure is logged as an error and otherwise ignored: the suite then times out
    /// waiting for the record and reports which one is missing.
    func record(_ kind: ProbeRecordKind, token: String? = nil, values: [String: String] = [:]) {
        let pid = ProcessInfo.processInfo.processIdentifier
        let record = ProbeRecord(kind: kind, role: role, pid: pid, token: token, values: values)
        let name = "\(DispatchTime.now().uptimeNanoseconds)-\(pid)-\(kind.rawValue)-\(UUID().uuidString).json"
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(record)
            try data.write(to: folder.appending(path: name), options: .atomic)
            Log.platform.notice(
                "probe \(role.rawValue, privacy: .public) recorded \(kind.rawValue, privacy: .public)")
        } catch {
            Log.platform.error(
                "probe could not write \(kind.rawValue, privacy: .public): \(String(describing: error), privacy: .public)")
        }
    }
}

/// One observation of a probe process, as the suite decodes it.
struct ProbeRecord: Codable, Equatable {
    /// What was observed.
    let kind: ProbeRecordKind
    /// Which role observed it.
    let role: ProbeRole
    /// The observing process.
    let pid: Int32
    /// The token of the command this record answers; absent for records no command asked for.
    let token: String?
    /// The observed values by name; their meaning depends on `kind` and on the command.
    let values: [String: String]
}

/// What a record observed.
enum ProbeRecordKind: String, Codable, Equatable {
    /// A process started: its pid, parent, bundle identifier, executable, build ID and activation policy.
    case launched
    /// A command was performed; `values` hold its outcome.
    case commandResult
    /// A command could not be decoded; `values` name the reason.
    case commandRefused
    /// A notification response (click, reply, action) reached this process.
    case notificationResponse
    /// A second UI-role instance found the first one, yielded activation to it and is exiting.
    case activatorYielded
    /// The running UI role activated itself for a relayed activation.
    case activated
    /// A one-shot probe finished; `values` hold its outcome.
    case oneShotResult
    /// The headless role received a reopen or open request from LaunchServices (`event`: `reopen` or `open`),
    /// which is how a Finder or Dock open would reach it instead of starting the UI role (W0-8, PN-M3).
    case reopened
    /// A process signal posted by another process reached this one (`signal` names it, PN-P4).
    case signalReceived
    /// The glass probe shell's window became visible: its number, frames and expected colours (W14.16).
    case glassShellShown
    /// The glass probe shell performed a command; the facts after it.
    case glassShellChanged
    /// The glass probe shell saw the screen locked (at its start, or `com.apple.screenIsLocked` later): its window
    /// cannot show, so the check stops at once instead of waiting for a record that cannot come (W14.16).
    case glassShellLocked
}

/// The role a probe process plays.
enum ProbeRole: String, Codable, Equatable, CaseIterable {
    /// The headless role stand-in, started by launchd.
    case agent
    /// The UI role stand-in, started by LaunchServices.
    case app
    /// A one-shot probe.
    case oneShot
}
