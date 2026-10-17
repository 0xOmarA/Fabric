import FabricTestHarness
import FabricTestScratch
import Foundation

/// The audit bundle of the secrets audit (backbone 7.6, ES 1.12 step 8; BB-A17), with the system suites' host inside it.
///
/// `scripts/bundle.sh --audit` assembles `FabricAudit.app` beside the bundle: its own identifier (`<id>.audit`) and the
/// `OSLogPreferences` that persist debug entries and private data of Fabric's subsystem. The unified log applies a
/// bundle's preferences to every executable in its `Contents/MacOS`, so the built `FabricHost` copied there runs both
/// host roles under them, which is how the audit drives login, refresh, recovery, backup, verification and sends that the
/// bundled app's interface would otherwise need a person for. The bundle is the release channel's (`app.fabric.mac`,
/// the subsystem the hosts log under), signed ad hoc as a test bundle, so assembling it needs no signing identity and
/// no Keychain access, and it is built in a SwiftPM folder of its own (`build/audit-swiftpm`) so the running test
/// build's folder is never locked by a second `swift build`.
enum AuditBundle {
    /// The SwiftPM folder of the audit bundle's build.
    static let buildFolder = HarnessEnvironment.current.repositoryRoot.appending(path: "build/audit-swiftpm", directoryHint: .isDirectory)

    /// Assembles the audit bundle into a folder of the running test's scratch scope and places the host in it; returns
    /// the host's path inside the bundle.
    static func assembleHost() throws -> AuditHost {
        let output = try TestScratch.newFolder(named: "audit-bundle")
        let script = HarnessEnvironment.current.repositoryRoot.appending(path: "scripts/bundle.sh")
        let outcome = try ToolRun.run(
            script.path(percentEncoded: false),
            [
                "--channel", "release", "--configuration", "debug", "--test-bundle", "--sign", "adhoc", "--audit", "--output",
                output.path(percentEncoded: false), "--scratch-path", buildFolder.path(percentEncoded: false),
            ])
        guard outcome.status == 0 else {
            throw AgentRigError.tool("bundle.sh --audit exited \(outcome.status): \(outcome.standardError.suffix(2_000))")
        }
        let app = output.appending(path: "FabricAudit.app", directoryHint: .isDirectory)
        let preferences = try ToolRun.run(
            "/usr/bin/plutil", ["-extract", "OSLogPreferences", "json", "-o", "-", app.appending(path: "Contents/Info.plist").path(percentEncoded: false)])
        guard preferences.status == 0, preferences.standardOutput.contains("Enable-Private-Data") else {
            throw AgentRigError.tool("the audit bundle carries no OSLogPreferences: \(preferences.standardError)")
        }
        let host = app.appending(path: "Contents/MacOS/FabricHost", directoryHint: .notDirectory)
        try FileManager.default.copyItem(at: try HostExecutable.url(), to: host)
        return AuditHost(app: app, executable: host)
    }
}

/// The audit bundle with the host placed in it.
struct AuditHost: Sendable {
    /// `FabricAudit.app`.
    let app: URL
    /// `FabricAudit.app/Contents/MacOS/FabricHost`.
    let executable: URL
}
