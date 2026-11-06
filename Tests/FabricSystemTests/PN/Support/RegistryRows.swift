import FabricCore
import FabricTestHarness
import Foundation

/// Rows of the root's `registry.sqlite` rewritten by the system's `sqlite3` while no host runs (a counterpart that
/// shares no code with Fabric): what another build left in the registry, for PN-S41's sweep rules (PN 1.8.5).
enum RegistryRows {
    /// A stage code no build of this tree writes (EI 1.8 codes are append-only and end at 5): a newer build's stage,
    /// which this build reads as `AccountStage.unknown`.
    static let newerBuildStage: Int64 = 99

    /// Sets `account`'s `stage` to `code` with no payload, advancing `stage_seq` as every transition does.
    static func setStage(_ code: Int64, of account: AccountKey, in scenario: SystemScenario) throws {
        try setStage(code, of: account, registry: scenario.root.appending(path: "registry.sqlite", directoryHint: .notDirectory))
    }

    /// `setStage(_:of:in:)` on the registry file `registry` (a rig root's).
    static func setStage(_ code: Int64, of account: AccountKey, registry: URL) throws {
        let write = Process()
        write.executableURL = URL(filePath: "/usr/bin/sqlite3")
        write.arguments = [
            "-cmd", ".timeout 5000", registry.path(percentEncoded: false),
            "UPDATE account SET stage = \(code), stage_detail = NULL, stage_seq = stage_seq + 1 WHERE account_key = '\(account.rawValue)';",
        ]
        write.standardOutput = FileHandle.nullDevice
        write.standardError = FileHandle.nullDevice
        try write.run()
        write.waitUntilExit()
        let stages = try DatabaseWriteLock.values(of: "SELECT stage FROM account WHERE account_key = '\(account.rawValue)'", in: registry)
        guard write.terminationStatus == 0, stages == [String(code)] else {
            throw HarnessFailure.malformed(what: "the registry row of \(account.rawValue)", reason: "stage \(stages) after setting \(code)")
        }
    }
}
