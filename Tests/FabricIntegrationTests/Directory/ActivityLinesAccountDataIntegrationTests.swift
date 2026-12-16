import FabricCore
import FabricJSON
import FabricStore
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import FabricWork
import Testing

/// The activity line choices against tuwunel (DESIGN 3.8.8.6; DC 13.2, 13.3): two devices of one account, as the
/// person's two Macs, write the same conversation's `app.fabric.activity_lines` and Settings', each through Fabric's
/// shared-document edit (latest copy plus the change), and the first device's store reads every choice once its
/// normal sync brings the other device's.
@Suite(.serialized, .scratchDirectory)
struct ActivityLinesAccountDataIntegrationTests {
    /// Device A hides joins in a conversation, device B then always shows pins in it and enables deleted messages in
    /// Settings, and A finally hides name and picture changes in the conversation: neither device's write loses the
    /// other's, and A's store, through its own sync, reads the conversation's three overrides and Settings' choice.
    @Test
    func twoDevicesChoicesMergeAndArriveThroughSync() async throws {
        try await LedgerEngine.with { fixture in
            let owner = try await LedgerEngine.acquire(fixture)
            let room = try await fixture.createRoom(name: "Choices")
            let deviceB = try await fixture.net.server.anotherDevice(of: fixture.net.alice, named: "second mac")

            try await fixture.writeSharedDocument(.roomActivityLines(room, .set([.joinsAndLeaves: .alwaysHide])))
            try await Self.write(.roomActivityLines(room, .set([.pins: .alwaysShow])), as: deviceB, on: fixture.net)
            try await Self.write(.activityLines(.set(.deletedMessages, .show)), as: deviceB, on: fixture.net)
            try await fixture.writeSharedDocument(.roomActivityLines(room, .set([.profileChanges: .alwaysHide])))
            // All edits precede initial sync. A missing choice must fail an assertion once that sync commits.
            try await owner.syncUntilCommitted { snapshot throws(StoreFailure) in try EngineProbes.token(snapshot) != nil }
            let conversation = try await owner.read { snapshot throws(StoreFailure) in try ActivityLineChoices.conversation(room, in: snapshot) }
            let settings = try await owner.read { snapshot throws(StoreFailure) in try ActivityLineChoices.settings(in: snapshot) }
            await owner.release()

            #expect(conversation.overrides == [.joinsAndLeaves: .alwaysHide, .pins: .alwaysShow, .profileChanges: .alwaysHide])
            #expect(settings.hidden == ActivityLineSettings.standard.hidden.subtracting([.deletedMessages]))
            #expect(conversation.shows(.deletedMessages, under: settings))
            #expect(conversation.shows(.pins, under: settings))
        }
    }

    /// Sends one edit as device B, another client of the same account: the same latest copy plus the change, with B's
    /// own access token.
    private static func write(_ edit: SharedDocumentEdit, as device: TestAccount, on net: NetFixture) async throws {
        let keyed = try KeyedDocumentEdit(edit)
        let path = try Self.path(of: keyed.key, user: device.userID)
        let read = try await net.server.request(RawAdminRequest(method: .get, path: path, body: nil), as: device)
        let latest: LatestDocument =
            read.status == 404 ? .absent : .present(try JSONObject(json: try read.requiring(status: 200..<300, path: path).document().root))
        guard case .write(.content(let content)) = SharedDocumentMerge.merge(keyed, onto: latest, policy: .waitForUser) else {
            throw HarnessFailure.malformed(what: "activity line edit", reason: "no content write after the merge")
        }
        _ = try await net.server.request(RawAdminRequest(method: .put, path: path, body: .object(content)), as: device)
            .requiring(status: 200..<300, path: path)
    }

    /// The account-data path of `key`.
    private static func path(of key: SharedDocumentKey, user: UserId) throws -> String {
        switch key {
        case .globalAccountData(let type): return "/_matrix/client/v3/user/\(user.rawValue)/account_data/\(type.rawValue)"
        case .roomAccountData(let room, let type): return "/_matrix/client/v3/user/\(user.rawValue)/rooms/\(room.rawValue)/account_data/\(type.rawValue)"
        case .state, .pushRule, .roomTags: throw HarnessFailure.malformed(what: "activity line edit", reason: "not account data")
        }
    }
}
