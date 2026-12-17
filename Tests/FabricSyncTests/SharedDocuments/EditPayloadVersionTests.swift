import FabricAPI
import FabricCore
import FabricJSON
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import FabricWork
import Foundation
import Testing

/// Mixed-version owners must be able to run supported edits without losing newer ones.
@Suite(.scratchDirectory)
struct EditPayloadVersionTests {
    static let room = try! RoomId("!design:example.org")

    /// A v1 owner can apply the topic and ignore commands but must leave the activity choice for a newer owner.
    @Test func anOlderBuildRunsTheEditsItReadsAndHoldsTheRest() async throws {
        let harness = try await DocumentHarness.make()
        let topic = Self.path(GetRoomStateWithKey(roomId: Self.room, eventType: try EventType("m.room.topic"), stateKey: StateKey("")))
        let ignored = Self.path(GetAccountData(userId: DocumentHarness.me, type: "m.ignored_user_list"))
        let activity = Self.path(GetAccountData(userId: DocumentHarness.me, type: "app.fabric.activity_lines"))
        harness.server.store(try Self.object(#"{"topic":"First"}"#), at: topic)
        let older = try VersionOneBuild(harness: harness)
        let retitle = try await Self.submit(.topic(Self.room, .set("Second")), to: harness)
        let choice = try await Self.submit(.activityLines(.set(.joinsAndLeaves, .hide)), to: harness)

        let olderImport = try await older.importer.importPending()
        let ignore = try await Self.submit(.ignoredUsers(.add(try UserId("@bob:example.org"))), to: harness)
        let newerImport = try await harness.importer.importPending()
        let written = try await Self.versions(of: [retitle, choice, ignore], in: harness)
        try await older.runUntilQuiescent()
        let activityAfterOlder = harness.server.document(at: activity)
        let heldByOlder = try await Self.versions(of: [retitle, choice, ignore], in: harness)
        let outcome = try await harness.run(choice)
        let left = try await Self.versions(of: [retitle, choice, ignore], in: harness)

        #expect(olderImport.imported.map { IntentID($0) } == [retitle])
        #expect(olderImport.waiting.map { IntentID($0) } == [choice])
        #expect(newerImport.imported.map { IntentID($0) } == [choice, ignore])
        #expect(written == [1, 2, 1])
        #expect(heldByOlder == [nil, 2, nil])
        #expect(activityAfterOlder == nil)
        #expect(harness.server.document(at: topic)?["topic"] == "Second")
        #expect(harness.server.document(at: ignored) != nil)
        #expect(outcome == .succeeded)
        #expect(left == [nil, nil, nil])
        #expect(harness.server.document(at: activity) != nil)
    }

    /// A step the new build takes keeps the row at the version it was written at: an edit version 1 knows, whose write
    /// landed but whose answer was lost, waits to retry at version 1 after the merge step rewrote its payload, so an
    /// older build that takes over the store still runs it.
    @Test func aStepTakenByTheNewBuildKeepsTheRowsVersion() async throws {
        let harness = try await DocumentHarness.make()
        let path = Self.path(GetAccountData(userId: DocumentHarness.me, type: "m.ignored_user_list"))
        harness.server.loseResponses(ofPutsAt: path, count: 1)
        let intent = try await harness.submit(.ignoredUsers(.add(try UserId("@bob:example.org"))))

        let run = try await harness.launch(watching: intent)
        let waiting = try await harness.header(of: intent)
        await run.stop()

        guard case .found(let row) = waiting else {
            Issue.record("the edit's row was gone after its lost write")
            return
        }
        #expect(row.state == .pending)
        #expect(row.payloadVersion.value == 1)
        #expect(harness.server.requests.filter { $0.hasPrefix("PUT") }.count == 1)
    }

    @Test func theNewBuildReadsEveryVersionAndAnOlderOneRefusesTheNewer() async throws {
        let harness = try await DocumentHarness.make()
        let older = try VersionOneBuild(harness: harness)
        let payload = SharedDocumentEditPayload(
            edit: try KeyedDocumentEdit(.activityLines(.set(.joinsAndLeaves, .hide))), intent: IntentID.random())
        let bytes = payload.jsonValue().encoded()

        let byNewer = try [1, 2, 3].map { version in
            harness.kinds.decodeFixture(kind: UserDocuments.kindID, version: try PayloadVersion(version), payload: bytes)
        }
        let byOlder = try [1, 2, 3].map { version in
            older.kinds.decodeFixture(kind: UserDocuments.kindID, version: try PayloadVersion(version), payload: bytes)
        }

        #expect(UserDocuments.payloadVersions == DeclaredPayloadVersions(oldestReadable: 1, current: 3))
        #expect(EditSharedDocumentCommand.payloadVersions == DeclaredPayloadVersions(oldestReadable: 1, current: 3))
        #expect(IdentityDocuments.payloadVersions == .firstOnly)
        #expect(byNewer.map(Self.isDecoded) == [true, true, true])
        #expect(byOlder.map(Self.isUnknownVersion) == [false, true, true])
    }

    /// Submits `edit` as the UI does, without importing it, and returns its intent.
    static func submit(_ edit: SharedDocumentEdit, to harness: DocumentHarness) async throws -> IntentID {
        let keyed = try KeyedDocumentEdit(edit)
        let command = try Command(EditSharedDocumentCommand(keyed), lane: keyed.lane, origin: .ui)
        _ = try await harness.submitter.submit(command)
        return IntentID(command.id)
    }

    /// The stored payload version of each intent, nil for one with no row.
    static func versions(of intents: [IntentID], in harness: DocumentHarness) async throws -> [Int64?] {
        var versions: [Int64?] = []
        for intent in intents {
            guard case .found(let header) = try await harness.header(of: intent) else {
                versions.append(nil)
                continue
            }
            versions.append(header.payloadVersion.value)
        }
        return versions
    }

    /// Whether a fixture decoded.
    static func isDecoded(_ decoding: FixtureDecoding) -> Bool {
        if case .decoded = decoding {
            return true
        }
        return false
    }

    /// Whether a fixture was refused for its version.
    static func isUnknownVersion(_ decoding: FixtureDecoding) -> Bool {
        if case .unknownVersion = decoding {
            return true
        }
        return false
    }

    /// The request path of `endpoint`, as the memory server keys documents.
    static func path<E: Endpoint>(_ endpoint: E) -> String {
        endpoint.target.removingPercentEncoding ?? endpoint.target
    }

    /// The object a JSON text holds.
    static func object(_ text: String) throws -> JSONObject {
        try JSONObject(json: JSONDocument.parse(Array(text.utf8)).root)
    }
}

/// A build before the activity lines: it reads and writes the user's documents' edits and their command at version 1
/// only, over the same store, inbox and server as the harness.
private struct VersionOneBuild {
    let kinds: IntentKindRegistry
    let importer: CommandImporter
    /// The harness it shares.
    let harness: DocumentHarness

    /// The older build beside `harness`.
    init(harness: DocumentHarness) throws {
        let editor = SharedDocumentEditor(account: DocumentHarness.me, accountKey: harness.schema.store.account, sender: harness.server)
        var kinds = IntentKindRegistry()
        try kinds.register(SharedDocumentEditKind<VersionOneUserDocuments>(editor: editor))
        try kinds.register(SharedDocumentEditKind<IdentityDocuments>(editor: editor))
        var handlers = CommandHandlerRegistry()
        try handlers.register(VersionOneEditHandler(documents: SharedDocumentImport(kinds: kinds)))
        self.kinds = kinds
        self.harness = harness
        importer = CommandImporter(inbox: harness.inbox, writer: harness.writer, handlers: handlers, time: harness.time.timeSource)
    }

    /// Runs its engine until it has nothing left to do, then stops it.
    func runUntilQuiescent() async throws {
        let engine = IntentEngine(
            writer: harness.writer, readers: harness.readers, feed: harness.feed, kinds: kinds, conditions: AlwaysOnline(),
            time: harness.time.timeSource, jitter: .none)
        _ = try await engine.runUntilQuiescent()
        await engine.stop()
    }
}

/// The user's documents' kind at version 1 only.
private enum VersionOneUserDocuments: SharedDocumentClass {
    /// `sync.sharedDocumentEdit`.
    static var kindID: IntentKindID { UserDocuments.kindID }
    /// `userVisible`.
    static var profile: RetryProfile { .userVisible }
    /// Version 1 only.
    static var payloadVersions: DeclaredPayloadVersions { .firstOnly }
}

/// The edit command at version 1 only.
private struct VersionOneEditCommand: CommandPayload {
    /// `sync.editSharedDocument`.
    static var kind: CommandKindID { EditSharedDocumentCommand.kind }

    /// The command as the new build decodes it.
    let command: EditSharedDocumentCommand

    /// Decodes `{edit}`.
    init(json: JSONView) throws(JSONDecodingError) {
        command = try EditSharedDocumentCommand(json: json)
    }

    /// Encodes `{edit}`.
    func jsonValue() -> JSONValue {
        command.jsonValue()
    }
}

/// The older build's import of the edit command.
private struct VersionOneEditHandler: CommandHandler {
    /// The older build's import.
    let documents: SharedDocumentImport

    /// Queues the edit.
    func handle(_ command: ImportedCommand<VersionOneEditCommand>, in txn: inout WriteTransaction) throws(StoreFailure) {
        _ = try documents.enqueue(command.payload.command.edit, intent: NewEditIntent(command: command.context), in: &txn)
    }
}
