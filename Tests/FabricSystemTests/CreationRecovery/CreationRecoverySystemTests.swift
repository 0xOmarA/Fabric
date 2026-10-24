import FabricCore
import FabricJSON
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// Account creation recovery across processes (EI 1.9, PN 1.3.3; PLAN W12.5): a member sign-in through an app host's
/// `signIn` line, the production `SignInSurface.model`, killed at a crash point of account creation, and the next app
/// launch's `CreationRecovery`, which decides from the creation transaction's own `credentials` row. Each test runs under
/// the plain proxy and under the `spec-minimum` and `hostile` profiles too (PLAN W12.5), so the sign-in's discovery and
/// `/login` and the finished account's first sync go through those answers as well.
@Suite(.serialized, .scratchDirectory)
struct CreationRecoverySystemTests {
    /// A sign-in killed at `creation.afterRow` and at `creation.afterBinding` is undone at the next launch: its row,
    /// item and store files are gone, and the relaunched app sent no request. Killed at
    /// `creation.afterCreationTransaction` it is finished: the row becomes `active`, the account is owned and syncs with
    /// the stored token, and no sign-in is asked for. The same kill with the store's file unreadable, and again with the
    /// account directory's search permission removed (`EACCES`, which only a lookup that treats `ENOENT` alone as absence
    /// tells apart from a missing store, build note b), leaves the row `creating` and the item and the store untouched;
    /// the launch after that, with the file readable, finishes it.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(15)), arguments: SalvageProfile.allCases)
    func aHalfCreatedAccountIsFinishedOrUndoneAtTheNextLaunch(_ profile: SalvageProfile) async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            try await scenario.proxy.setProfiles(profile.profiles, for: .userAgentPrefix("Fabric"))
            let rounds = HalfCreation(scenario: scenario)

            // Act
            let afterRow = try await Self.killedThenRelaunched(rounds, at: "creation.afterRow", prefix: "hcrow")
            let afterBinding = try await Self.killedThenRelaunched(rounds, at: "creation.afterBinding", prefix: "hcbind")
            let committed = try await rounds.killed(at: "creation.afterCreationTransaction", prefix: "hccommit")
            let finishMark = try await scenario.proxy.logMark()
            let finishing = try await scenario.launch(.app)
            let finished = try await finishing.creationRecovery()
            try await finishing.waitForOwning(committed.account, timeout: .seconds(90))
            let synced = try await eventuallyFinds("the finished account syncs", timeout: .seconds(90), interval: .milliseconds(200)) {
                try await finishing.syncToken(of: committed.account)
            }
            try await finishing.quit()
            let requestsWhileFinishing = try await scenario.proxy.log(since: finishMark)
            let unreadableFile = try await Self.leftThenFinished(rounds, prefix: "hcfile", blocking: .storeFile)
            let deniedSearch = try await Self.leftThenFinished(rounds, prefix: "hcsearch", blocking: .directorySearch)

            // Assert
            for round in [afterRow, afterBinding] {
                #expect(round.recovered == [RecoveredCreation(account: round.account, outcome: "undone")])
                #expect(round.rowsAfter.isEmpty)
                #expect(!round.itemAfter)
                #expect(round.filesAfter.isEmpty)
                #expect(round.requests.isEmpty, "the undoing launch sent \(round.requests.map(\.path))")
            }
            #expect(finished == [RecoveredCreation(account: committed.account, outcome: "finished")])
            #expect(try rounds.row(of: committed.account)?.stage == HalfCreation.activeStage)
            #expect(!synced.isEmpty)
            #expect(!requestsWhileFinishing.contains { $0.path.hasSuffix("/login") }, "the finished account asked for a sign-in")
            #expect(requestsWhileFinishing.contains { $0.path.hasSuffix("/sync") && $0.accessToken != nil })
            for round in [unreadableFile, deniedSearch] {
                #expect(round.blocked == [RecoveredCreation(account: round.account, outcome: "leftUnreadable")])
                #expect(round.stageWhileBlocked == HalfCreation.creatingStage)
                #expect(round.itemWhileBlocked)
                #expect(!round.digestsBefore.isEmpty)
                #expect(round.digestsAfterBlock == round.digestsBefore)
                #expect(round.readable == [RecoveredCreation(account: round.account, outcome: "finished")])
                #expect(round.stageAfter == HalfCreation.activeStage)
            }
        }
    }

    /// A sign-in that started before the runtime (`--runtime held`) and is held right after its binding transaction
    /// (the Keychain's read in the creation's custody check waits for the user) is skipped by the launch's recovery that
    /// runs meanwhile (build note a): its row, item and bound store stay, and once the Keychain answers the sign-in
    /// completes `active` with its store and the account is owned.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(5)), arguments: SalvageProfile.allCases)
    func aLaunchRecoveryLeavesASignInHeldAfterItsBinding(_ profile: SalvageProfile) async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            try await scenario.proxy.setProfiles(profile.profiles, for: .userAgentPrefix("Fabric"))
            let rounds = HalfCreation(scenario: scenario)
            let user = try await scenario.instance.registerUser(prefix: "hcheld")
            let app = try await scenario.launch(.app, arguments: ["--runtime", "held"])
            try await app.command("keychain", ["state": "awaitingUser"])
            let signIn = Task { try await app.signIn(user, homeserver: scenario.homeserver) }
            let waiting = try await app.channel.waitForEvent(named: "keychain", timeout: .seconds(90))
            let held = try AccountKey(try waiting.data.decode(String.self, at: "waiting"))

            // Act
            try await app.command("start")
            let recovered = try await app.creationRecovery()
            let stageDuringHold = try rounds.row(of: held)?.stage
            let entriesDuringHold = rounds.storeEntries(of: held)
            try await app.command("keychain", ["state": "unlocked"])
            let created = try await signIn.value
            try await app.waitForOwning(created, timeout: .seconds(90))

            // Assert
            #expect(recovered == [RecoveredCreation(account: held, outcome: "leftRunning")])
            #expect(stageDuringHold == HalfCreation.creatingStage)
            #expect(entriesDuringHold.contains("store.sqlite"))
            #expect(created == held)
            #expect(try rounds.row(of: created)?.stage == HalfCreation.activeStage)
            #expect(try rounds.hasItem(created))
        }
    }

    /// Kills a sign-in at `point`, then launches an app host and reads what its recovery left: rows, item, files and the
    /// requests the launch sent.
    private static func killedThenRelaunched(_ rounds: HalfCreation, at point: String, prefix: String) async throws -> UndoneRound {
        let killed = try await rounds.killed(at: point, prefix: prefix)
        let mark = try await rounds.scenario.proxy.logMark()
        let host = try await rounds.scenario.launch(.app)
        let recovered = try await host.creationRecovery()
        let rows = try rounds.registryRows()
        let item = try rounds.hasItem(killed.account)
        let files = rounds.storeEntries(of: killed.account)
        try await host.quit()
        let requests = try await rounds.scenario.proxy.log(since: mark)
        return UndoneRound(account: killed.account, recovered: recovered, rowsAfter: rows, itemAfter: item, filesAfter: files, requests: requests)
    }

    /// Kills a sign-in after its creation transaction, makes its store unreadable as `blocking` says while no host runs,
    /// launches (the recovery leaves the row), restores the store and launches again (the recovery finishes it).
    private static func leftThenFinished(_ rounds: HalfCreation, prefix: String, blocking: StoreBlock) async throws -> UnreadableRound {
        let killed = try await rounds.killed(at: "creation.afterCreationTransaction", prefix: prefix)
        let digestsBefore = try rounds.storeDigests(of: killed.account)
        let blocked = try blocking.apply(to: rounds.directory(of: killed.account))
        let blockedHost = try await rounds.scenario.launch(.app)
        let leftAlone = try await blockedHost.creationRecovery()
        let stageWhileBlocked = try rounds.row(of: killed.account)?.stage
        let itemWhileBlocked = try rounds.hasItem(killed.account)
        try await blockedHost.quit()
        try blocked.restore()
        let digestsAfterBlock = try rounds.storeDigests(of: killed.account)
        let readableHost = try await rounds.scenario.launch(.app)
        let readable = try await readableHost.creationRecovery()
        try await readableHost.waitForOwning(killed.account, timeout: .seconds(90))
        let stageAfter = try rounds.row(of: killed.account)?.stage
        try await readableHost.quit()
        return UnreadableRound(
            account: killed.account, blocked: leftAlone.filter { $0.account == killed.account }, stageWhileBlocked: stageWhileBlocked,
            itemWhileBlocked: itemWhileBlocked, digestsBefore: digestsBefore, digestsAfterBlock: digestsAfterBlock,
            readable: readable.filter { $0.account == killed.account }, stageAfter: stageAfter)
    }
}

/// How a store is made unreadable while no host runs.
private enum StoreBlock {
    /// `store.sqlite` without read or write permission: opening it fails.
    case storeFile
    /// The account directory without search permission: looking for the store answers `EACCES`.
    case directorySearch

    /// Blocks the store in `directory`; returns how to undo it.
    func apply(to directory: URL) throws -> AppliedBlock {
        let target: URL =
            switch self {
            case .storeFile: directory.appending(path: "store.sqlite", directoryHint: .notDirectory)
            case .directorySearch: directory
            }
        let path = target.path(percentEncoded: false)
        let original = try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int ?? 0o700
        let blocked =
            switch self {
            case .storeFile: 0o000
            case .directorySearch: 0o600
            }
        try FileManager.default.setAttributes([.posixPermissions: blocked], ofItemAtPath: path)
        return AppliedBlock(path: path, permissions: original)
    }
}

/// A block to undo: the path and its permissions before.
private struct AppliedBlock {
    /// The blocked path.
    let path: String
    /// Its permissions before the block.
    let permissions: Int

    /// Restores the permissions.
    func restore() throws {
        try FileManager.default.setAttributes([.posixPermissions: permissions], ofItemAtPath: path)
    }
}

/// What one round killed before its creation transaction saw.
private struct UndoneRound {
    /// The account the killed creation left.
    let account: AccountKey
    /// The next launch's resolutions.
    let recovered: [RecoveredCreation]
    /// The registry rows after it.
    let rowsAfter: [RegistryRowReading]
    /// Whether the item stayed.
    let itemAfter: Bool
    /// The account directory's entries after it.
    let filesAfter: [String]
    /// The requests the launch sent.
    let requests: [ProxyLogEntry]
}

/// What one unreadable round saw.
private struct UnreadableRound {
    /// The account the killed creation left.
    let account: AccountKey
    /// The blocked launch's resolutions of it.
    let blocked: [RecoveredCreation]
    /// Its stage after the blocked launch.
    let stageWhileBlocked: Int64?
    /// Whether its item stayed through the blocked launch.
    let itemWhileBlocked: Bool
    /// The store's digests before the block.
    let digestsBefore: [String: [UInt8]]
    /// The store's digests once the block was lifted.
    let digestsAfterBlock: [String: [UInt8]]
    /// The readable launch's resolutions of it.
    let readable: [RecoveredCreation]
    /// Its stage after the readable launch.
    let stageAfter: Int64?
}
