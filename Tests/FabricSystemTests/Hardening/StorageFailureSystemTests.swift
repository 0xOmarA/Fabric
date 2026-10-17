import FabricCore
import FabricJSON
import FabricTestHarness
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// BB-A10 `storageFailuresNeverDeleteData`, the full system run (C15, C26, C79; backbone 5.2, 5.4; PLAN W13.1): storage
/// failures in a running owner pause its work and are visible, and never cost a byte of the store or the keys. The
/// storage part of W0.3 runs the same failures against a bare store; PN-S42 (`HealthSystemTests`,
/// `StoreDamageSystemTests`) covers what the notification side shows for them.
@Suite(.serialized, .scratchDirectory)
struct StorageFailureSystemTests {
    /// The disk fills during traffic: an agent-role host owns an encrypted account whose store sits on a 64 MB disk
    /// image (the account directory moved there while no host ran); the image is filled and Bob sends 24 large
    /// messages. The account reports `storageUnavailable(full)`; while the disk stays full and Bob sends five more
    /// messages, which the owner fetches again and again (every `/sync` it repeats fails to commit), the store file,
    /// the shared keychain, the stored events and the sync position stay exactly as they were. Once space is freed (and
    /// the machine wakes, which ends the backoff), every message sent before, during and after is stored exactly once.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(15)))
    func storageFailuresNeverDeleteData() async throws {
        // Arrange
        let image = try DiskImage.create(in: try TestScratch.newFolder(named: "disk"))
        defer { image.detach() }

        // Act
        let run = try await SystemScenario.with { scenario in
            try await DiskFullRun.perform(in: scenario, image: image)
        }

        // Assert
        #expect(run.whileFull.first == run.whileFull.last, "the store changed while the disk was full: \(run.whileFull)")
        #expect(run.repeatedSyncs >= 2, "the owner fetched \(run.repeatedSyncs) times while full")
        #expect(run.placements.count == run.sent.count)
        #expect(run.placements.allSatisfy { $0.placements == 1 }, "events stored other than once: \(run.placements.filter { $0.placements != 1 })")
    }

    /// The store or its key fails before the owner can use it, one case each: the closed store's bytes are flipped
    /// (`corrupt`), the store declares a schema only a newer build may write (`schemaTooNew`), or the shared keychain
    /// answers as a locked login keychain does (`keyUnavailable`). The next agent-role host reports the failure and owns
    /// nothing, and while Bob sends three messages the account directory's data files and the keychain stay
    /// byte-identical.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(10)), arguments: StoreFailureCase.allCases)
    func failedStoreOrKeyLeavesStoreAndKeyUnchanged(failure: StoreFailureCase) async throws {
        // Arrange
        let expected = failure.health

        // Act
        let run = try await SystemScenario.with { scenario in
            try await StoreFailureRun.perform(failure, in: scenario)
        }

        // Assert
        #expect(run.reported.contains { report in expected.allSatisfy { report.contains($0) } }, "health reported: \(run.reported)")
        #expect(run.before == run.after, "files changed: \(Set(run.before.keys).union(run.after.keys).filter { run.before[$0] != run.after[$0] })")
        #expect(!run.owned)
    }
}

/// The disk-full run of BB-A10.
enum DiskFullRun {
    /// Runs it: messages before, the disk filled during traffic, readings while full, space freed, the rest stored.
    static func perform(in scenario: SystemScenario, image: DiskImage) async throws -> DiskFullOutcome {
        let first = try await scenario.launch(.agent)
        let account = try await scenario.signedIn("diskfull", through: first)
        let bob = try await scenario.peer("bob")
        let room = try await scenario.sharedRoom(account, with: bob, encryption: .encrypted)
        var sent: [EventId] = []
        for index in 0..<10 {
            sent.append(try await bob.sendText("before \(index)", to: room))
        }
        try await scenario.waitForDecrypted(sent, account: account, through: first)
        try await first.quit()
        try MovedAccount.move(account, in: scenario, to: image.mountPoint)
        let agent = try await scenario.launch(.agent)
        try await agent.waitForOwning(account.key)
        _ = try image.exhaustSpace()
        try DiskRemainder.fill(image.mountPoint)
        for index in 0..<DiskRemainder.messages {
            sent.append(try await bob.sendText("during \(index) \(DiskRemainder.padding())", to: room))
        }
        try await agent.waitForHealth("storageUnavailable", of: account.key)
        let rows = StoreRows(account, in: scenario)
        let before = try await StoreReading.take(account, rows: rows, agent: agent, scenario: scenario)
        let mark = try await scenario.logMark()
        for index in 0..<5 {
            sent.append(try await bob.sendText("still full \(index)", to: room))
        }
        try await eventually("the owner fetches twice more while full", timeout: .seconds(180), interval: .milliseconds(250)) {
            try await scenario.syncLog(since: mark).filter { $0.progress == .finished && $0.status == 200 }.count >= 2
        }
        let repeated = try await scenario.syncLog(since: mark).filter { $0.progress == .finished && $0.status == 200 }.count
        let after = try await StoreReading.take(account, rows: rows, agent: agent, scenario: scenario)
        try image.releaseSpace()
        try await agent.command("wake")
        try await scenario.waitForPlaced(sent, account: account, through: agent, timeout: .seconds(180))
        return DiskFullOutcome(
            whileFull: [before, after], repeatedSyncs: repeated, sent: sent, placements: try await agent.eventStates(sent, account: account.key))
    }
}

/// What the disk-full run saw.
struct DiskFullOutcome: Sendable {
    /// The readings taken once the failure was reported and again after more fetches.
    let whileFull: [StoreReading]
    /// Answered `/sync` requests between the two readings.
    let repeatedSyncs: Int
    /// Every message Bob sent.
    let sent: [EventId]
    /// Their placements at the end.
    let placements: [EventState]
}

/// The store as the disk-full run compares it: the store file's and the keychain's bytes, the stored events and the
/// sync position.
struct StoreReading: Sendable, Equatable {
    /// SHA-256 of `store.sqlite`.
    let storeFile: [String: [UInt8]]
    /// SHA-256 of the shared keychain.
    let keychain: [String: [UInt8]]
    /// `event` rows.
    let events: Int64
    /// The stored `next_batch`.
    let position: String?

    /// Reads the store of `account`.
    static func take(_ account: SystemAccount, rows: StoreRows, agent: SystemHost, scenario: SystemScenario) async throws -> StoreReading {
        StoreReading(
            storeFile: try RootFiles.digests(of: ["store.sqlite"], in: rows.file.deletingLastPathComponent()),
            keychain: try RootFiles.digests(of: ["host-keychain.json"], in: scenario.root), events: try rows.integer("SELECT count(*) FROM event"),
            position: try await agent.syncToken(of: account.key))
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
    /// Signs an account in through an app host that then quits, applies `failure` while no host holds the store (the
    /// locked keychain is the agent's own view, set before the app hands over), lets the agent meet it, has Bob send
    /// three messages, and reads the files before the agent ran and once it answered a control line after them.
    static func perform(_ failure: StoreFailureCase, in scenario: SystemScenario) async throws -> StoreFailureOutcome {
        var standingBy: SystemHost?
        if failure == .keyUnavailable {
            let agent = try await scenario.launch(.agent)
            try await agent.command("keychain", ["state": "locked"])
            standingBy = agent
        }
        let app = try await scenario.launch(.app)
        let account = try await scenario.signedIn("damaged", through: app)
        let bob = try await scenario.peer("bob")
        let room = try await scenario.sharedRoom(account, with: bob, encryption: .encrypted)
        try await bob.sendText("before the failure", to: room)
        try await app.quit()
        let directory = scenario.root.appending(path: "accounts/\(account.key.rawValue)", directoryHint: .isDirectory)
        switch failure {
        case .corrupt:
            try StoreFiles.flip(["store.sqlite", "store.sqlite-wal"], in: directory)
        case .schemaTooNew:
            try SchemaStamp.raiseMinimumWriterBuild(of: directory.appending(path: "store.sqlite", directoryHint: .notDirectory))
        case .keyUnavailable:
            break
        }
        let names = try FailureFiles.names(in: directory)
        let before = try FailureFiles.digests(names, in: directory, root: scenario.root)
        let owner: SystemHost
        if let standingBy {
            owner = standingBy
        } else {
            owner = try await scenario.launch(.agent)
        }
        try await owner.waitForHealth(failure.health[0], of: account.key)
        for index in 0..<3 {
            try await bob.sendText("after the failure \(index)", to: room)
        }
        try await owner.command("status")
        let after = try FailureFiles.digests(names, in: directory, root: scenario.root)
        return StoreFailureOutcome(
            reported: owner.healthStates(of: account.key), before: before, after: after,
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
