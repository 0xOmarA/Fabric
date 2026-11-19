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

/// Each shared-document edit is written at the lowest payload version that expresses it (backbone 4.2): every edit
/// version 1 knew stays at 1, the activity-line edits are at 2 and an image's description at 3, so an older build keeps
/// importing and running the edits it reads and holds only the ones it cannot, without losing them.
@Suite(.scratchDirectory)
struct EditPayloadVersionTests {
    /// The room the room edits are of.
    static let room = try! RoomId("!design:example.org")

    /// The original pack with both images.
    private static let originalPack = #"{"images":{"cat":{"url":"mxc://example.org/cat"},"dog":{"url":"mxc://example.org/dog"}}}"#

    /// The pack after describing the cat and removing the dog.
    private static let editedPack = #"{"images":{"cat":{"url":"mxc://example.org/cat","body":"a cat"}}}"#

    /// The command and the intent row of every edit kind, and of every image pack change, are written at the version
    /// pinned here, so nobody raises one by accident: version 1 for each kind version 1 knew, 2 for the activity lines, 3
    /// for an image's description.
    @Test func everyEditKindIsWrittenAtItsPinnedVersion() async throws {
        // Arrange
        let harness = try await DocumentHarness.make()
        let samples = try EditSamples.all()
        let documents = SharedDocumentImport(kinds: harness.kinds)
        let intents = samples.map { _ in IntentID.random() }

        // Act
        let commands = try samples.map { sample in
            let keyed = try KeyedDocumentEdit(sample.edit)
            return (sample.name, try Command(EditSharedDocumentCommand(keyed), lane: keyed.lane, origin: .ui).payloadVersion.value)
        }
        let keyed = try samples.map { try KeyedDocumentEdit($0.edit) }
        try await harness.write { txn throws(StoreFailure) in
            for (edit, id) in zip(keyed, intents) {
                _ = try documents.enqueue(edit, intent: NewEditIntent(id: id, source: .internalWork, trace: TraceID.random()), in: &txn)
            }
        }
        var rows: [String: Int64] = [:]
        for (sample, id) in zip(samples, intents) {
            guard case .found(let header) = try await harness.header(of: id) else {
                continue
            }
            rows[sample.name] = header.payloadVersion.value
        }

        // Assert
        #expect(Dictionary(uniqueKeysWithValues: commands) == EditSamples.pinned)
        #expect(rows == EditSamples.pinned)
    }

    /// An older build that reads only version 1 imports the version 1 commands and leaves the description (version 3) and
    /// the activity-line choice (version 2) in its inbox, with the pack's next edit waiting behind the description on
    /// its lane; once the new build has imported them, the older engine runs the version 1 edits the new build wrote,
    /// holds the version 2 and 3 rows as foreign and the pack's lane behind them, and loses nothing: the new build then
    /// reads and runs every one, in the pack lane's order.
    @Test func anOlderBuildRunsTheEditsItReadsAndHoldsTheRest() async throws {
        // Arrange
        let harness = try await DocumentHarness.make()
        let pack = Self.path(GetRoomStateWithKey(roomId: Self.room, eventType: try EventType("m.room.image_pack"), stateKey: StateKey("cats")))
        let topic = Self.path(GetRoomStateWithKey(roomId: Self.room, eventType: try EventType("m.room.topic"), stateKey: StateKey("")))
        let ignored = Self.path(GetAccountData(userId: DocumentHarness.me, type: "m.ignored_user_list"))
        let activity = Self.path(GetAccountData(userId: DocumentHarness.me, type: "app.fabric.activity_lines"))
        let seeded = try Self.object(Self.originalPack)
        harness.server.store(seeded, at: pack)
        harness.server.store(try Self.object(#"{"topic":"First"}"#), at: topic)
        let older = try VersionOneBuild(harness: harness)
        let describe = try await Self.submit(.imagePack(Self.room, StateKey("cats"), .describeImage("cat", body: "a cat")), to: harness)
        let remove = try await Self.submit(.imagePack(Self.room, StateKey("cats"), .removeImage("dog")), to: harness)
        let retitle = try await Self.submit(.topic(Self.room, .set("Second")), to: harness)
        let choice = try await Self.submit(.activityLines(.set(.joinsAndLeaves, .hide)), to: harness)

        // Act
        let olderImport = try await older.importer.importPending()
        let ignore = try await Self.submit(.ignoredUsers(.add(try UserId("@bob:example.org"))), to: harness)
        let newerImport = try await harness.importer.importPending()
        let written = try await Self.versions(of: [describe, remove, retitle, choice, ignore], in: harness)
        try await older.runUntilQuiescent()
        let packAfterOlder = harness.server.document(at: pack)
        let activityAfterOlder = harness.server.document(at: activity)
        let heldByOlder = try await Self.versions(of: [describe, remove, retitle, choice, ignore], in: harness)
        let outcome = try await harness.run(describe)
        let left = try await Self.versions(of: [describe, remove, retitle, choice, ignore], in: harness)

        // Assert
        #expect(olderImport.imported.map { IntentID($0) } == [retitle])
        #expect(olderImport.waiting.map { IntentID($0) } == [describe, remove, choice])
        #expect(newerImport.imported.map { IntentID($0) } == [describe, remove, choice, ignore])
        #expect(written == [3, 1, 1, 2, 1])
        #expect(heldByOlder == [3, 1, nil, 2, nil])
        #expect(packAfterOlder == seeded)
        #expect(activityAfterOlder == nil)
        #expect(harness.server.document(at: topic)?["topic"] == "Second")
        #expect(harness.server.document(at: ignored) != nil)
        #expect(outcome == .succeeded)
        #expect(left == [nil, nil, nil, nil, nil])
        #expect(harness.server.document(at: pack) == (try Self.object(Self.editedPack)))
        #expect(harness.server.document(at: activity) != nil)
    }

    /// A step the new build takes keeps the row at the version it was written at: an edit version 1 knows, whose write
    /// landed but whose answer was lost, waits to retry at version 1 after the merge step rewrote its payload, so an
    /// older build that takes over the store still runs it.
    @Test func aStepTakenByTheNewBuildKeepsTheRowsVersion() async throws {
        // Arrange
        let harness = try await DocumentHarness.make()
        let path = Self.path(GetAccountData(userId: DocumentHarness.me, type: "m.ignored_user_list"))
        harness.server.loseResponses(ofPutsAt: path, count: 1)
        let intent = try await harness.submit(.ignoredUsers(.add(try UserId("@bob:example.org"))))

        // Act
        let run = try await harness.launch(watching: intent)
        let waiting = try await harness.header(of: intent)
        await run.stop()

        // Assert
        guard case .found(let row) = waiting else {
            Issue.record("the edit's row was gone after its lost write")
            return
        }
        #expect(row.state == .pending)
        #expect(row.payloadVersion.value == 1)
        #expect(harness.server.requests.filter { $0.hasPrefix("PUT") }.count == 1)
    }

    /// The new build reads its edit payloads at every version from 1 to 3, and a build that declares only version 1
    /// refuses the version 2 and 3 payloads rather than decoding them.
    @Test func theNewBuildReadsEveryVersionAndAnOlderOneRefusesTheNewer() async throws {
        // Arrange
        let harness = try await DocumentHarness.make()
        let older = try VersionOneBuild(harness: harness)
        let payload = SharedDocumentEditPayload(
            edit: try KeyedDocumentEdit(.imagePack(Self.room, StateKey("cats"), .describeImage("cat", body: "a cat"))), intent: IntentID.random())
        let bytes = payload.jsonValue().encoded()

        // Act
        let byNewer = try [1, 2, 3].map { version in
            harness.kinds.decodeFixture(kind: UserDocuments.kindID, version: try PayloadVersion(version), payload: bytes)
        }
        let byOlder = try [1, 2, 3].map { version in
            older.kinds.decodeFixture(kind: UserDocuments.kindID, version: try PayloadVersion(version), payload: bytes)
        }

        // Assert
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

/// One edit of each kind, named by its kind (and by its change, for image packs).
enum EditSamples {
    /// The version each sample is written at.
    static let pinned: [String: Int64] = [
        "direct": 1, "ignoredUsers": 1, "recentEmoji": 1, "invitePermission": 1, "imagePackRooms": 1, "keyBackup": 1,
        "secretStorageKey": 1, "secret": 1, "defaultKey": 1, "rollbackMarker": 1, "retiredRollbackMarker": 1, "powerLevels": 1,
        "pinnedEvents": 1, "imagePack.create": 1, "imagePack.describe": 1, "imagePack.addImage": 1, "imagePack.renameImage": 1,
        "imagePack.removeImage": 1, "imagePack.delete": 1, "imagePack.describeImage": 3, "serverACL": 1, "canonicalAlias": 1,
        "spaceChild": 1, "spaceParent": 1, "topic": 1, "pushRule": 1, "roomTags": 1, "identityServer": 1, "acceptedTerms": 1,
        "activityLines": 2, "roomActivityLines": 2,
    ]

    /// Every sample.
    static func all() throws -> [(name: String, edit: SharedDocumentEdit)] {
        let room = EditPayloadVersionTests.room
        let other = try RoomId("!other:example.org")
        let bob = try UserId("@bob:example.org")
        let key = try SecretStorageKeyID("K")
        let pack = StateKey("cats")
        let shortcode = try ImagePackShortcode("c")
        return [
            ("direct", .direct(.add(bob, room))),
            ("ignoredUsers", .ignoredUsers(.add(bob))),
            ("recentEmoji", .recentEmoji(.used(try RecentEmoji("👍")))),
            ("invitePermission", .invitePermission(.setDefaultAction(.block))),
            ("imagePackRooms", .imagePackRooms(.enable(room, pack))),
            ("keyBackup", .keyBackup(.set(.enabled))),
            ("secretStorageKey", .secretStorageKey(key, .clearKey(written: try EditPayloadVersionTests.object("{}")))),
            ("secret", .secret(.crossSigningMaster, try SecretPatch(addition: nil, removals: [key]))),
            ("defaultKey", .defaultKey(.compareAndSwitch(expected: .key(try SecretStorageKeyID("old")), to: try SecretStorageKeyID("new")))),
            ("rollbackMarker", .rollbackMarker(try DeviceId("DEVICE"), .advanceMarker(try MarkerStoreID("store-1"), try MarkerWatermark(CustodyWatermark(7))))),
            ("retiredRollbackMarker", .retiredRollbackMarker(try DeviceId("DEVICE"))),
            ("powerLevels", .powerLevels(room, .setUser(bob, try PowerLevel(50)), .none)),
            ("pinnedEvents", .pinnedEvents(room, .pin(try EventId("$3")))),
            ("imagePack.create", .imagePack(room, pack, .create(ImagePackDescription(displayName: "Cats", avatar: nil, usage: nil)))),
            ("imagePack.describe", .imagePack(room, pack, .describe(.displayName("Q")))),
            ("imagePack.addImage", .imagePack(room, pack, .addImage(NewPackImage(shortcode: shortcode, url: try MxcUri("mxc://example.org/c"), body: nil, info: nil)))),
            ("imagePack.renameImage", .imagePack(room, pack, .renameImage(from: "a", to: shortcode))),
            ("imagePack.removeImage", .imagePack(room, pack, .removeImage("a"))),
            ("imagePack.delete", .imagePack(room, pack, .delete)),
            ("imagePack.describeImage", .imagePack(room, pack, .describeImage("a", body: "A"))),
            ("serverACL", .serverACL(room, .add(.deny, try ACLPattern("evil.example")), ServerACLGuard(keeping: try ServerName("example.org")))),
            ("canonicalAlias", .canonicalAlias(room, .clearMain)),
            ("spaceChild", .spaceChild(space: other, child: room, .remove)),
            ("spaceParent", .spaceParent(child: room, parent: other, .remove)),
            ("topic", .topic(room, .set("Second"))),
            ("pushRule", .pushRule(PushRuleTarget(kind: .override, rule: SharedDocumentKey.RuleID(".m.rule.master")), .setEnabled(.enabled))),
            ("roomTags", .roomTags(room, .remove(.favourite))),
            ("identityServer", .identityServer(.disable)),
            ("acceptedTerms", .acceptedTerms(.accept(["https://id.example/terms-en"]))),
            ("activityLines", .activityLines(.set(.joinsAndLeaves, .hide))),
            ("roomActivityLines", .roomActivityLines(room, .set([.joinsAndLeaves: .alwaysHide]))),
        ]
    }
}

/// A build before the activity lines: it reads and writes the user's documents' edits and their command at version 1
/// only, over the same store, inbox and server as the harness.
private struct VersionOneBuild {
    /// Its intent kinds.
    let kinds: IntentKindRegistry
    /// Its importer.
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
    /// Version 1 only.
    static var payloadVersions: DeclaredPayloadVersions { .firstOnly }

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
