import FabricAPI
import FabricCore
@testable import FabricHostKit
import FabricJSON
import FabricTestHarness
import FabricTestScratchTesting
import FabricTestServer
import Foundation
import Testing

/// BB-A10, the store and key failures a FabricHost owner meets before it can use the store (C15, C26, C79; backbone 5.2,
/// 5.4; PLAN W13.1): they are visible and never cost a byte of the store or the keys. A full disk is no longer a system
/// run (run-17 CR-STORAGE): the store layer covers every write of a transaction (`FabricStoreTests.StorageFailureTests`),
/// the running owner's health and backoff run in process (`FabricRuntimeTests.DiskFullRuntimeTests`), and one real full
/// volume checks the test VFS's fault (`FabricIntegrationTests.DiskFullParityTests`). PN-S42 (`StoreDamageSystemTests`)
/// covers what the notification side shows for store damage.
@Suite(.scratchDirectory)
struct StorageFailureSystemTests {
    /// The store or its key fails before the owner can use it, one case each, on the in-process `HostRig`: the closed
    /// store's bytes are flipped (`corrupt`), the store declares a schema only a newer build may write
    /// (`schemaTooNew`), or the shared keychain answers as a locked login keychain does (`keyUnavailable`). The next
    /// agent member reports the failure and owns nothing, and once Bob sent three messages and the rig settled, the
    /// account directory's data files and the keychain are byte-identical.
    @Test(arguments: StoreFailureCase.allCases)
    func failedStoreOrKeyLeavesStoreAndKeyUnchanged(failure: StoreFailureCase) async throws {
        try await HostRig.with(named: "store-failure-\(failure.rawValue)") { rig in
            // Arrange
            let expected = failure.health

            // Act
            let run = try await StoreFailureRun.perform(failure, in: rig)

            // Assert
            #expect(run.reported.contains { report in expected.allSatisfy { report.contains($0) } }, "health reported: \(run.reported)")
            #expect(run.before == run.after, "files changed: \(Set(run.before.keys).union(run.after.keys).filter { run.before[$0] != run.after[$0] })")
            #expect(!run.before.isEmpty)
            #expect(run.sent == 3)
            #expect(!run.owned)
        }
    }
}

/// The failures of a store or its key that the owner meets before it can use them.
enum StoreFailureCase: String, Sendable, CaseIterable, CustomTestStringConvertible {
    /// The closed store's header and second page flipped.
    case corrupt
    /// The store's sync module declares a minimum writer build above this build.
    case schemaTooNew
    /// The shared keychain locked for the agent.
    case keyUnavailable

    /// The case's name.
    var testDescription: String {
        rawValue
    }

    /// What the agent's health reports: the state, then the problem it names.
    var health: [String] {
        switch self {
        case .corrupt: ["storageUnavailable", "corrupt"]
        case .schemaTooNew: ["storageUnavailable", "readOnly"]
        case .keyUnavailable: ["sealingKeyUnavailable"]
        }
    }
}

/// One store or key failure, run.
enum StoreFailureRun {
    /// Signs an account in through an app member that then quits, applies `failure` while no member holds the store
    /// (the locked keychain is the agent's own view, set before the app hands over), lets the agent meet it, has Bob
    /// send three messages, and reads the files before the agent ran and once the rig settled after them.
    static func perform(_ failure: StoreFailureCase, in rig: HostRig) async throws -> StoreFailureOutcome {
        IdleServer.answer(rig.server)
        var standingBy: RigHost?
        if failure == .keyUnavailable {
            let agent = try await rig.launch(.agent)
            try await agent.command("keychain", ["state": "locked"])
            try await rig.time.settle()
            standingBy = agent
        }
        let app = try await rig.launch(.app)
        let account = try await rig.signIn("damaged", through: app)
        _ = try await app.waitForOwning(account.key)
        let bob = try InProcessPeer(connection: rig.server, account: try rig.model.registerUser("bob"))
        try await bob.uploadKeys(oneTimeKeys: 5)
        let room = try await bob.createRoom(inviting: [account.user.userId])
        try await rig.time.settle()
        try await app.command("submit", ["account": .string(account.key.rawValue), "membership": ["room": .string(room.rawValue), "action": "join"]])
        try await rig.time.settle()
        _ = try await bob.send(text: "before the failure", in: room)
        try await rig.time.settle()
        try await app.quit()
        let directory = rig.root.appending(path: "accounts/\(account.key.rawValue)", directoryHint: .isDirectory)
        switch failure {
        case .corrupt:
            try StoreFiles.flip(["store.sqlite", "store.sqlite-wal"], in: directory)
        case .schemaTooNew:
            try SchemaStamp.raiseMinimumWriterBuild(of: directory.appending(path: "store.sqlite", directoryHint: .notDirectory))
        case .keyUnavailable:
            break
        }
        let names = try FailureFiles.names(in: directory)
        let before = try FailureFiles.digests(names, in: directory, root: rig.root)
        let owner: RigHost
        if let standingBy {
            // The standing agent wakes once the app's `app.lock` is let go, which no settle waits for (a member standing
            // by on a lock counts as settled), so its report is waited for as an event.
            owner = standingBy
            _ = try await owner.next(event: "health") { data in
                (try? data.decode(String.self, at: "account")) == account.key.rawValue
                    && (try? data.decode(String.self, at: "health"))?.contains(failure.health[0]) == true
            }
        } else {
            owner = try await rig.launch(.agent)
        }
        try await rig.time.settle()
        for index in 0..<3 {
            _ = try await bob.send(text: "after the failure \(index)", in: room)
        }
        try await rig.time.settle()
        let after = try FailureFiles.digests(names, in: directory, root: rig.root)
        let sent = rig.model.timeline(of: room).filter { $0.sender == bob.userId.rawValue && $0.type == "m.room.encrypted" }.count - 1
        return StoreFailureOutcome(
            reported: SwapHealth.texts(of: account.key, in: owner), before: before, after: after, sent: sent,
            owned: owner.ownership(of: account.key).contains { $0.state == "owning" })
    }
}

/// What a store or key failure run saw.
struct StoreFailureOutcome: Sendable {
    /// The agent's health reports.
    let reported: [String]
    /// The files' digests before the agent ran.
    let before: [String: [UInt8]]
    /// The files' digests after it met the failure.
    let after: [String: [UInt8]]
    /// How many of Bob's messages after the failure the server holds.
    let sent: Int
    /// Whether the agent owned the account.
    let owned: Bool
}

/// The digests a failure run compares.
enum FailureFiles {
    /// The regular files of the account directory that hold its data: not SQLite's shared-memory index (rebuilt by
    /// every reader) and not the ownership lock file, whose generation every acquisition attempt bumps before it
    /// opens the store (backbone 3.2), which is bookkeeping of the attempt, not data.
    static func names(in directory: URL) throws -> [String] {
        try RootFiles.entries(of: directory).filter { name in
            let values = try directory.appending(path: name).resourceValues(forKeys: [.isRegularFileKey])
            return values.isRegularFile == true && !name.hasSuffix("-shm") && !name.hasSuffix(".lock")
        }
    }

    /// The account directory's `names` and the shared keychain.
    static func digests(_ names: [String], in directory: URL, root: URL) throws -> [String: [UInt8]] {
        try RootFiles.digests(of: names, in: directory).merging(RootFiles.digests(of: ["host-keychain.json"], in: root)) { first, _ in first }
    }
}

/// A store that only a newer build may write, made with the system's `sqlite3` while no host holds it.
enum SchemaStamp {
    /// Raises every schema module's minimum writer build above any build, as a newer build that changed the schema
    /// incompatibly records it (backbone 3.8).
    static func raiseMinimumWriterBuild(of store: URL) throws {
        let probe = Process()
        probe.executableURL = URL(filePath: "/usr/bin/sqlite3")
        probe.arguments = [store.path(percentEncoded: false), "UPDATE schema_module SET min_writer_build = 9223372036854775000;"]
        probe.standardOutput = FileHandle.nullDevice
        probe.standardError = FileHandle.nullDevice
        try probe.run()
        probe.waitUntilExit()
        guard probe.terminationStatus == 0 else {
            throw HarnessFailure.malformed(what: "sqlite3 schema stamp", reason: "exit \(probe.terminationStatus)")
        }
    }
}
