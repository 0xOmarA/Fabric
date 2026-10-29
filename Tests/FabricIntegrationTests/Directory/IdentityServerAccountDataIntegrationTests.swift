import FabricAPI
import FabricCore
import FabricJSON
import FabricStore
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import Testing

/// `m.identity_server` against tuwunel (client-server-api "Identity server account data"; EI 1.37; DC 13.3): the
/// user's choice is written through Fabric's shared-document edit path and comes back through sync, and the selection
/// the identity session reads follows it.
@Suite(.serialized, .scratchDirectory)
struct IdentityServerAccountDataIntegrationTests {
    /// After the first sync the selection is `unanswered` (the event is absent and Fabric writes no default); Alice's
    /// choice of a server and then of none (`"base_url": null`) each reach tuwunel as one merged `PUT`, sync back into
    /// the store as written, and turn the selection into that server and then `disabled`.
    @Test(.engineGate(.shared), .reservedServerSlots(1))
    func identityServerChoiceAndNullRoundTripThroughTuwunel() async throws {
        try await LedgerEngine.with(suite: "w122-identity-server") { fixture in
            // Arrange
            let owner = try await LedgerEngine.acquire(fixture)
            let editor = SharedDocumentEditor(account: fixture.alice, accountKey: fixture.net.account, sender: fixture.net.coordinator)
            let server = try IdentityServerURL(validating: "https://id.example.org")
            try await owner.syncUntilCommitted { snapshot throws(StoreFailure) in try IdentityServerSelection.read(in: snapshot) != .notYetKnown }
            let first = try await owner.read { snapshot throws(StoreFailure) in try IdentityServerSelection.read(in: snapshot) }

            // Act
            try await Self.write(.identityServer(.use(server)), with: editor)
            try await owner.syncUntilCommitted { snapshot throws(StoreFailure) in Self.baseURL(in: snapshot) == .string(server.baseText) }
            let chosen = try await owner.read { snapshot throws(StoreFailure) in try IdentityServerSelection.read(in: snapshot) }
            try await Self.write(.identityServer(.disable), with: editor)
            try await owner.syncUntilCommitted { snapshot throws(StoreFailure) in Self.baseURL(in: snapshot) == .null }
            let disabled = try await owner.read { snapshot throws(StoreFailure) in try IdentityServerSelection.read(in: snapshot) }
            await owner.release()

            // Assert
            #expect(first == .unanswered)
            #expect(chosen == .server(server))
            #expect(disabled == .disabled)
        }
    }

    /// The `base_url` member of the synced `m.identity_server`, nil while the store holds no such event or member.
    private static func baseURL(in snapshot: borrowing ReadTransaction) -> JSONValue? {
        guard let bytes = try? snapshot.query(GlobalDocumentProbe.ofType, "m.identity_server").first,
            let object = try? JSONObject(json: JSONDocument.parse(bytes).root)
        else {
            return nil
        }
        return object["base_url"]
    }

    /// Sends one edit as `sync.editSharedDocument` does after its merge: read the latest document, merge, send the
    /// frozen request once (a refusal throws).
    private static func write(_ edit: SharedDocumentEdit, with editor: SharedDocumentEditor) async throws {
        let keyed = try KeyedDocumentEdit(edit)
        let latest = try await editor.fetchLatest(keyed.key, trace: .random())
        guard case .write(let write) = SharedDocumentMerge.merge(keyed, onto: latest, policy: .waitForUser) else {
            throw HarnessFailure.malformed(what: "identity server edit", reason: "no write after the merge")
        }
        try await editor.put(write, to: keyed.key, trace: .random())
    }
}
