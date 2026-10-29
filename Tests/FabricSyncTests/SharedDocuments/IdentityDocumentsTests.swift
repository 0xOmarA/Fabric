import FabricAPI
import FabricCore
import FabricJSON
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import FabricWork
import Testing

/// The identity session's account data (EI 1.37, DC 13.3): the `m.identity_server` choice and the `m.accepted_terms`
/// list as shared-document edits, and the selection the store reads from them.
@Suite(.scratchDirectory)
struct IdentityDocumentsTests {
    /// `use` writes the URL text and `disable` an explicit `null`, each keeping the document's other members, and a
    /// document already holding the value needs no write.
    @Test func identityServerPatchWritesTheChoiceAndKeepsOtherMembers() throws {
        // Arrange
        let server = try IdentityServerURL(validating: "https://id.example.org")
        let use = try KeyedDocumentEdit(.identityServer(.use(server)))
        let disable = try KeyedDocumentEdit(.identityServer(.disable))
        let other = JSONObject(members: [JSONObject.Member(key: "org.example.x", value: .bool(true))])
        let chosen = JSONObject(members: [JSONObject.Member(key: "base_url", value: "https://id.example.org")])

        // Act
        let used = SharedDocumentMerge.merge(use, onto: .present(other), policy: .waitForUser)
        let disabled = SharedDocumentMerge.merge(disable, onto: .absent, policy: .waitForUser)
        let unchanged = SharedDocumentMerge.merge(use, onto: .present(chosen), policy: .waitForUser)

        // Assert
        #expect(use.key == .globalAccountData(try EventType("m.identity_server")))
        #expect(
            used
                == .write(
                    .content(
                        JSONObject(members: [
                            JSONObject.Member(key: "org.example.x", value: .bool(true)), JSONObject.Member(key: "base_url", value: "https://id.example.org"),
                        ]))))
        #expect(disabled == .write(.content(JSONObject(members: [JSONObject.Member(key: "base_url", value: .null)]))))
        #expect(unchanged == .alreadyApplied)
    }

    /// Accepting appends each URL `accepted` lacks once, after the earlier ones, keeping other members; a list that
    /// already holds every URL needs no write; an `accepted` that is not a list waits for the user.
    @Test func acceptedTermsAppendOnceKeepingEarlierURLsAndOtherMembers() throws {
        // Arrange
        let edit = try KeyedDocumentEdit(.acceptedTerms(.accept(["https://id.example/terms-en", "https://id.example/privacy-en"])))
        let earlier = JSONObject(members: [
            JSONObject.Member(key: "accepted", value: ["https://other.example/terms", "https://id.example/privacy-en"]),
            JSONObject.Member(key: "org.example.x", value: 1),
        ])
        let complete = JSONObject(members: [
            JSONObject.Member(key: "accepted", value: ["https://id.example/privacy-en", "https://id.example/terms-en"])
        ])
        let broken = JSONObject(members: [JSONObject.Member(key: "accepted", value: "not a list")])

        // Act
        let appended = SharedDocumentMerge.merge(edit, onto: .present(earlier), policy: .waitForUser)
        let created = SharedDocumentMerge.merge(edit, onto: .absent, policy: .waitForUser)
        let applied = SharedDocumentMerge.merge(edit, onto: .present(complete), policy: .waitForUser)
        let waiting = SharedDocumentMerge.merge(edit, onto: .present(broken), policy: .waitForUser)

        // Assert
        #expect(
            appended
                == .write(
                    .content(
                        JSONObject(members: [
                            JSONObject.Member(
                                key: "accepted", value: ["https://other.example/terms", "https://id.example/privacy-en", "https://id.example/terms-en"]),
                            JSONObject.Member(key: "org.example.x", value: 1),
                        ]))))
        #expect(
            created
                == .write(
                    .content(JSONObject(members: [
                        JSONObject.Member(key: "accepted", value: ["https://id.example/terms-en", "https://id.example/privacy-en"])
                    ]))))
        #expect(applied == .alreadyApplied)
        #expect(waiting == .needsAttention(.globalAccountData(try EventType("m.accepted_terms"))))
    }

    /// The selection is not known before the stream has a token; then a missing event or `base_url` is unanswered,
    /// `null` disabled, an `https` URL that server, an `http` one misconfigured; the account's pending choice is laid
    /// over the synced one at once.
    @Test func identityServerSelectionFollowsAccountDataAndThePendingChoice() async throws {
        // Arrange
        let unit = try await IdentityDocumentsUnit.make()
        let server = try IdentityServerURL(validating: "https://id.example.org")
        var seen: [IdentityServerSelection] = []

        // Act
        seen.append(try await unit.selection())
        try await unit.startStreaming()
        seen.append(try await unit.selection())
        try await unit.setGlobal("m.identity_server", content: #"{"org.example.x":true}"#)
        seen.append(try await unit.selection())
        try await unit.setGlobal("m.identity_server", content: #"{"base_url":null}"#)
        seen.append(try await unit.selection())
        try await unit.setGlobal("m.identity_server", content: "{\"base_url\":\"https://id.example.org/\"}")
        seen.append(try await unit.selection())
        try await unit.setGlobal("m.identity_server", content: "{\"base_url\":\"http://id.example.org\"}")
        seen.append(try await unit.selection())
        try await unit.enqueue(.identityServer(.disable))
        seen.append(try await unit.selection())

        // Assert
        #expect(seen == [.notYetKnown, .unanswered, .unanswered, .disabled, .server(server), .misconfigured, .disabled])
    }

    /// The accepted URLs are the synced list with the account's pending append laid over it; none without the event.
    @Test func acceptedTermsDocumentReadsTheListWithThePendingAppend() async throws {
        // Arrange
        let unit = try await IdentityDocumentsUnit.make()
        try await unit.startStreaming()
        let before = try await unit.accepted()
        try await unit.setGlobal("m.accepted_terms", content: "{\"accepted\":[\"https://id.example/privacy-en\"]}")

        // Act
        let synced = try await unit.accepted()
        try await unit.enqueue(.acceptedTerms(.accept(["https://id.example/terms-en"])))
        let overlaid = try await unit.accepted()

        // Assert
        #expect(before.isEmpty)
        #expect(synced == ["https://id.example/privacy-en"])
        #expect(overlaid == ["https://id.example/privacy-en", "https://id.example/terms-en"])
    }
}

/// A store of DC's modules with the shared-document edit kinds registered, for the identity documents' reads.
private struct IdentityDocumentsUnit {
    /// The store.
    let schema: SchemaFixture
    /// Its writer.
    let writer: FencedWriter
    /// Its readers.
    let readers: ReaderPool
    /// The edits' import.
    let documents: SharedDocumentImport
    /// The commit clocks.
    let time: ManualTimeSource

    /// A fresh unit.
    static func make() async throws -> IdentityDocumentsUnit {
        let schema = try SchemaFixture.fresh()
        let lease = try await FileLeaseAcquirer(modules: schema.modules, build: BuildIdentity.buildNumber)
            .acquire(schema.store, as: .app, wait: .immediate)
        let writer = try FencedWriter(store: schema.store, lease: lease, registry: .empty, sealing: schema.keys, feed: ChangeFeed())
        let editor = SharedDocumentEditor(account: try UserId("@me:example.org"), accountKey: schema.store.account, sender: MemoryDocumentServer())
        var kinds = IntentKindRegistry()
        try kinds.register(SharedDocumentEditKind<UserDocuments>(editor: editor))
        try kinds.register(SharedDocumentEditKind<IdentityDocuments>(editor: editor))
        return IdentityDocumentsUnit(
            schema: schema, writer: writer, readers: try schema.readers(), documents: SharedDocumentImport(kinds: kinds), time: ManualTimeSource())
    }

    /// The selection a fresh snapshot reads.
    func selection() async throws -> IdentityServerSelection {
        try await readers.read { snapshot throws(StoreFailure) in try IdentityServerSelection.read(in: snapshot) }.value
    }

    /// The accepted URLs a fresh snapshot reads.
    func accepted() async throws -> [String] {
        try await readers.read { snapshot throws(StoreFailure) in try AcceptedTermsDocument.accepted(in: snapshot) }.value
    }

    /// Writes a streaming `sync_position`, as the skeleton's final segment leaves it.
    func startStreaming() async throws {
        try await write { txn throws(StoreFailure) in
            try txn.execute(IdentityDocumentsPosition.streaming, Parameters("s1", Int64(0), [UInt8](repeating: 0, count: 32)), effect: .bookkeeping)
        }
    }

    /// Writes the global account data `type` as a sync head segment does.
    func setGlobal(_ type: String, content: String) async throws {
        let event = Decoded<AccountDataEvent>.decode(from: try JSONDocument.parse(Array(#"{"type":"\#(type)","content":\#(content)}"#.utf8)).root)
        try await write { txn throws(StoreFailure) in
            try GlobalAccountData.write([event], creator: IntentCreator(kinds: IntentKindRegistry()), trace: TraceID.random(), in: &txn)
        }
    }

    /// Queues `edit` as the account's own pending edit.
    func enqueue(_ edit: SharedDocumentEdit) async throws {
        let keyed = try KeyedDocumentEdit(edit)
        let documents = documents
        try await write { txn throws(StoreFailure) in
            _ = try documents.enqueue(keyed, intent: NewEditIntent(id: IntentID.random(), source: .internalWork, trace: TraceID.random()), in: &txn)
        }
    }

    /// Runs `body` in one fenced write on the manual clock.
    private func write(_ body: @Sendable (inout WriteTransaction) throws(StoreFailure) -> Void) async throws {
        let now = time.timeSource.continuousNow
        _ = try await writer.write(.commandImport(TraceID.random()), context: CommitContext(attention: .none, now: now, receivedAt: now), body)
    }
}

/// Writes a streaming `sync_position` row.
private enum IdentityDocumentsPosition: StoreStatement {
    /// The row.
    case streaming

    /// Token, epoch, digest.
    typealias Bindings = Parameters<String, Int64, [UInt8]>

    /// The SQL.
    var sql: StaticString {
        "INSERT INTO sync_position (id, stream_phase, token, continuity_epoch, filter_digest) VALUES (1, 2, ?1, ?2, ?3)"
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}
