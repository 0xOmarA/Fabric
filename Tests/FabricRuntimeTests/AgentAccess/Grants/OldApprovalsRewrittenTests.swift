import FabricAPI
import FabricCore
import FabricE2EE
import FabricJSON
@testable import FabricRuntime
import FabricStore
@testable import FabricSync
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestTime
@testable import FabricWork
import Foundation
import Testing

/// A program approved in build 6, before the six asks (owner's rule: a program asks before it does what other people
/// see; agent access 4.2, 4.7), read from a data root build 6's own code wrote (`Build6Root`): Claude Code approved for
/// alice at Read and Send with the options in their first form, which build 6 reads as asking nothing; a
/// `respond_to_invite` accept it imported and that still waits to send; and a `join_conversation` join still in alice's
/// inbox. At this build's first launch the approval is rewritten in the second form, which build 6's decoder cannot
/// open; the queued join is refused at import and reads `cancelled`; the imported accept is removed before anything
/// runs, unless its request is under way; and a command the person allowed, or one the grant now asks nothing about,
/// still goes through.
@Suite(.scratchDirectory)
struct OldApprovalsRewrittenTests {
    /// The first launch's rewrite turns the first form into the second, means the same (every ask on, every other
    /// option kept), moves the module's generation so a running older background part re-reads it, leaves a body build
    /// 6's decoder refuses, and rewrites nothing at the next launch.
    @Test func firstLaunchRewritesTheOldApprovalSoBuildSixCannotReadIt() async throws {
        // Arrange
        let root = try Build6Root.copy("rewrite")
        let world = try await root.world()
        let before = try await Build6Root.options(of: world)
        let generation = try await world.registry.snapshot().generation

        // Act
        let rewritten = try await world.writer.resealFirstForm()
        let again = try await world.writer.resealFirstForm()
        let after = try await Build6Root.options(of: world)
        let moved = try await world.registry.snapshot().generation
        let grant = try #require(try await world.verified().grants[GrantWorld.claude.key]?.first)

        // Assert
        #expect((try? BuildSixOptions(json: before.root)) != nil)
        #expect((try? before.root.member("asks")) == nil)
        #expect(rewritten == 1)
        #expect(again == 0)
        #expect((try? after.root.member("asks")) != nil)
        #expect((try? BuildSixOptions(json: after.root)) == nil)
        #expect(moved > generation)
        #expect(grant.body.options == (try GrantOptions(json: before.root)))
        #expect(grant.body.options.asks == .everything)
    }

    /// The join build 6's background part left in alice's inbox, which asks about joining under the grant and has no
    /// answer, is refused at import: no intent is made, the inbox no longer holds it, and it reads `cancelled`.
    @Test func joinBuildSixQueuedIsRefusedAtImportAndReadsCancelled() async throws {
        // Arrange
        let root = try Build6Root.copy("queued")
        let owner = try await root.owner()
        let importer = CommandImporter(
            inbox: owner.inbox, writer: owner.writer, handlers: owner.handlers, time: ManualTimeSource().timeSource, agentGate: root.gate(),
            account: GrantWorld.alice)
        let before = try await owner.status(of: root.queued)

        // Act
        _ = try await importer.importPending()
        let after = try await owner.status(of: root.queued)
        let inInbox = try await owner.inbox.contains(root.queued)
        let intent = try await owner.hasIntent(root.queued)

        // Assert
        #expect(before == .found(.queued))
        #expect(after == .found(.cancelled))
        #expect(!inInbox)
        #expect(!intent)
    }

    /// The same queued join goes through when the person allowed its step, and when the grant now asks nothing about
    /// joining: the gate refuses only what would have had to be asked.
    @Test(arguments: [Build6Admission.allowedStep, .joiningNotAsked])
    func joinBuildSixQueuedImportsWhenItNeedsNoAsking(_ admission: Build6Admission) async throws {
        // Arrange
        let root = try Build6Root.copy("admitted")
        let world = try await root.world()
        switch admission {
        case .allowedStep:
            let store = try await AgentStatusStore.open(root.paths, profile: .app)
            _ = try await store.insertAccessStep(root.allowedStep(for: root.queued))
        case .joiningNotAsked:
            _ = try await world.writer.resealFirstForm()
            let options = GrantOptions.defaults.with(asks: AskChoices(notAsked: [.joining]))
            let client = try #require(try await world.registry.snapshot().clients.first { $0.identity.key == GrantWorld.claude.key })
            try await world.writer.setGrants(of: client, grants: [GrantWorld.alice: GrantWorld.body(options: options)])
        }
        let owner = try await root.owner()
        let importer = CommandImporter(
            inbox: owner.inbox, writer: owner.writer, handlers: owner.handlers, time: ManualTimeSource().timeSource, agentGate: root.gate(),
            account: GrantWorld.alice)

        // Act
        _ = try await importer.importPending()
        let intent = try await owner.hasIntent(root.queued)

        // Assert
        #expect(intent)
    }

    /// The accept build 6 imported, which waits to send with no marker of a request (a join's bytes are fixed when it is
    /// made), is removed by the owner's sweep before its engine starts: it reads `cancelled`, and a second sweep finds
    /// nothing.
    @Test func acceptBuildSixImportedIsCancelledBeforeAnythingSends() async throws {
        // Arrange
        let root = try Build6Root.copy("imported")
        let owner = try await root.owner()
        let before = try await owner.status(of: root.imported)
        let time = ManualTimeSource().timeSource

        // Act
        let cancelled = await AgentIntentSweep.run(
            writer: owner.writer, readers: owner.readers, kinds: owner.kinds, gate: root.gate(), account: GrantWorld.alice, context: .withoutAttention,
            time: time)
        let again = await AgentIntentSweep.run(
            writer: owner.writer, readers: owner.readers, kinds: owner.kinds, gate: root.gate(), account: GrantWorld.alice, context: .withoutAttention,
            time: time)
        let after = try await owner.status(of: root.imported)

        // Assert
        #expect(before != .found(.cancelled))
        #expect(before != .unknown)
        #expect(cancelled == 1)
        #expect(again == 0)
        #expect(after == .found(.cancelled))
    }

    /// The same accept with its request under way (its transmission marker armed) stays: it may have reached the server,
    /// and its operation reports what the server answers.
    @Test func acceptWhoseRequestIsUnderWayStays() async throws {
        // Arrange
        let root = try Build6Root.copy("armed")
        let owner = try await root.owner()
        _ = try await owner.writer.write(.commandImport(TraceID.random()), context: CryptoStore.context) { txn throws(StoreFailure) in
            try IntentTransmission.set(.armed, for: IntentID(root.imported), in: &txn)
        }

        // Act
        let cancelled = await AgentIntentSweep.run(
            writer: owner.writer, readers: owner.readers, kinds: owner.kinds, gate: root.gate(), account: GrantWorld.alice, context: .withoutAttention,
            time: ManualTimeSource().timeSource)
        let after = try await owner.status(of: root.imported)
        let intent = try await owner.hasIntent(root.imported)

        // Assert
        #expect(cancelled == 0)
        #expect(after != .found(.cancelled))
        #expect(intent)
    }
}

/// What lets the queued join through.
enum Build6Admission: Sendable, CaseIterable {
    /// The person allowed its step.
    case allowedStep
    /// The grant no longer asks before joining.
    case joiningNotAsked
}

/// A copy of the data root build 6 (`795dd0509`) wrote: `registry.sqlite` with Claude Code approved for alice at Read and
/// Send in the options' first form, the anchor item's bytes (`anchor.bin`), alice's account store and inbox, and the
/// IDs of the two commands (`commands.txt`). Every key is `TestSealing`'s for alice, as build 6's test world sealed it.
struct Build6Root {
    /// The checked-in root.
    static let fixture = URL(filePath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appending(path: "Tests/FabricStoreTests/Fixtures/agent-build6", directoryHint: .isDirectory)

    /// The copy.
    let paths: FabricPaths
    /// The `respond_to_invite` accept build 6 imported.
    let imported: CommandID
    /// The `join_conversation` join left in the inbox.
    let queued: CommandID

    /// A copy in a fresh scratch folder named `name`.
    static func copy(_ name: String) throws -> Build6Root {
        let folder = try TestScratch.newFolder(named: name)
        for item in try FileManager.default.contentsOfDirectory(at: fixture, includingPropertiesForKeys: nil) {
            try FileManager.default.copyItem(at: item, to: folder.appending(path: item.lastPathComponent))
        }
        var ids: [String: CommandID] = [:]
        for line in try String(contentsOf: folder.appending(path: "commands.txt"), encoding: .utf8).split(separator: "\n") {
            let parts = line.split(separator: " ")
            ids[String(parts[0])] = try CommandID(bytes: Self.bytes(ofHex: String(parts[1])))
        }
        return Build6Root(paths: FabricPaths(root: folder), imported: try #require(ids["imported"]), queued: try #require(ids["queued"]))
    }

    /// The bytes `hex` spells.
    static func bytes(ofHex hex: String) -> [UInt8] {
        let digits = Array(hex.utf8)
        return stride(from: 0, to: digits.count - 1, by: 2).compactMap { UInt8(String(decoding: digits[$0...$0 + 1], as: UTF8.self), radix: 16) }
    }

    /// The test world over the copy's registry, with build 6's anchor.
    func world() async throws -> GrantWorld {
        let anchor = try Data(contentsOf: paths.root.appending(path: "anchor.bin"))
        return try await GrantWorld.make(at: paths, anchor: MemoryGrantAnchor(value: Array(anchor)))
    }

    /// The import gate over the copy.
    func gate() -> AgentAskImportGate {
        AgentAskImportGate(paths: paths, profile: .app, sealing: TestSealing(accounts: [GrantWorld.alice]).sealing(for: GrantWorld.alice))
    }

    /// An allowed step for `command` of Claude Code on alice's account.
    func allowedStep(for command: CommandID) throws -> AccessStepRow {
        AccessStepRow(
            id: try StepID(bytes: Array(repeating: 7, count: 16)), client: GrantWorld.claude.key, account: GrantWorld.alice,
            kind: try StepKindName("join_conversation"), tool: try CommandTag("join_conversation"),
            arguments: try ArgumentDigest(bytes: Array(repeating: 4, count: 32)), command: command, state: .allowed, body: SealedStepBody(bytes: [7]),
            expiresAt: ServerInstant(milliseconds: 1_800_000_000_000))
    }

    /// Alice's store as this build's app owns it, migrated to this build's modules.
    func owner() async throws -> Build6Owner {
        let store = StoreLocation(root: paths, account: GrantWorld.alice)
        let modules = try AccountComposition.accountModules()
        let keys = TestSealing(accounts: [GrantWorld.alice]).sealing(for: GrantWorld.alice)
        let lease = try await FileLeaseAcquirer(modules: modules).acquire(store, as: .app, wait: .immediate)
        let writer = try FencedWriter(store: store, lease: lease, registry: .empty, sealing: keys, feed: ChangeFeed())
        _ = try await writer.runPendingMigrations(modules, trace: TraceID.random(), context: CryptoStore.context)
        let readers = try ReaderPool(store: store, connections: ReaderCount(1), profile: .host, sealing: keys)
        let inbox = try await InboxWriter.open(store.paths, profile: .app, sealing: keys, modules: .inbox)
        let own = OwnDevice(user: try UserId("@alice:fabric.test"), device: try DeviceId("BUILDSIX"), account: GrantWorld.alice)
        var kinds = IntentKindRegistry()
        try kinds.register(MembershipKind(device: own, sender: UnreachableServer(), kinds: IntentKindRegistry(), route: .member, versions: NoVersions()))
        var handlers = CommandHandlerRegistry()
        try handlers.register(JoinIntentHandler(creator: IntentCreator(kinds: kinds)))
        return Build6Owner(writer: writer, readers: readers, inbox: inbox, kinds: kinds, handlers: handlers)
    }

    /// The options of alice's grant as sealed, opened under her key.
    static func options(of world: GrantWorld) async throws -> JSONDocument {
        let row = try #require(try await world.registry.snapshot().grants.first { $0.client == GrantWorld.claude.key && $0.account == GrantWorld.alice })
        let keys = AccessKeyring(account: GrantWorld.alice, source: world.sealing)
        let plaintext = try keys.unseal(SealedBlob(bytes: row.body), column: .grantBody, rowKey: row.bodyRowKey)
        return try JSONDocument.parse(try JSONDocument.parse(plaintext).root.member("options").value().encoded())
    }
}

/// Alice's store, inbox and the membership kind as one owner holds them.
struct Build6Owner {
    /// The writer.
    let writer: FencedWriter
    /// The readers.
    let readers: ReaderPool
    /// The inbox.
    let inbox: InboxWriter
    /// The membership kind.
    let kinds: IntentKindRegistry
    /// The join's handler.
    let handlers: CommandHandlerRegistry

    /// How `command`, a membership command, reads now.
    func status(of command: CommandID) async throws -> OperationLookup {
        try await OperationStatusReader(kinds: try RegisteredKinds(RoomKindRegistrations.all)).status(
            of: command, kind: MembershipCommand.kind, readers: readers, inbox: inbox)
    }

    /// Whether `command` has an intent.
    func hasIntent(_ command: CommandID) async throws -> Bool {
        try await readers.read { snapshot throws(StoreFailure) -> Bool in
            if case .found = try IntentRecords.header(of: IntentID(command), in: snapshot) {
                return true
            }
            return false
        }.value
    }
}

/// Makes a join's intent, as the membership handler does for a join with no invite to share history for.
private struct JoinIntentHandler: CommandHandler {
    /// The payload.
    typealias Payload = MembershipCommand
    /// Creates the intent.
    let creator: IntentCreator

    /// Creates the intent.
    func handle(_ command: ImportedCommand<MembershipCommand>, in txn: inout WriteTransaction) throws(StoreFailure) {
        _ = try creator.insert(NewIntent<MembershipKind>(command: command.context, payload: command.payload, dependencies: []), in: &txn)
    }
}

/// Server versions never recorded: the membership kind is registered, never run.
private struct NoVersions: SupportedVersionsReading {
    /// Not loaded.
    func supportedVersions() async -> Knowledge<SupportedVersions> {
        .unknown(.notYetLoaded)
    }
}

/// The options decoder of build 6, which requires `new_people` and `joining` beside the other options.
private struct BuildSixOptions {
    /// Decodes as build 6 did.
    init(json: JSONView) throws(JSONDecodingError) {
        _ = try json.decode(EncryptedConversations.self, at: "encrypted")
        _ = try json.decode(AskFirst.self, at: "new_people")
        _ = try json.decode(AskFirst.self, at: "joining")
        _ = try json.decode(AskFirst.self, at: "files")
        _ = try json.decode(SendNotices.self, at: "sends")
        _ = try json.decode(PushEvents.self, at: "pushes")
    }
}
