import FabricAPI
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
    /// Device A hides joins in a conversation, device B then always shows pins in it and hides deleted messages in
    /// Settings, and A finally hides name and picture changes in the conversation: neither device's write loses the
    /// other's, and A's store, through its own sync, reads the conversation's three overrides and Settings' choice.
    @Test
    func twoDevicesChoicesMergeAndArriveThroughSync() async throws {
        try await LedgerEngine.with { fixture in
            // Arrange
            let owner = try await LedgerEngine.acquire(fixture)
            let room = try await fixture.createRoom(name: "Choices")
            let deviceA = SharedDocumentEditor(account: fixture.alice, accountKey: fixture.net.account, sender: fixture.net.coordinator)
            let deviceB = try await Self.secondDevice(of: fixture.net)

            // Act
            try await Self.write(.roomActivityLines(room, .set([.joinsAndLeaves: .alwaysHide])), with: deviceA)
            try await Self.write(.roomActivityLines(room, .set([.pins: .alwaysShow])), as: deviceB, on: fixture.net)
            try await Self.write(.activityLines(.set(.deletedMessages, .hide)), as: deviceB, on: fixture.net)
            try await Self.write(.roomActivityLines(room, .set([.profileChanges: .alwaysHide])), with: deviceA)
            try await owner.syncUntilCommitted { snapshot throws(StoreFailure) in
                let overrides = try ActivityLineChoices.conversation(room, in: snapshot).overrides
                let hidden = try ActivityLineChoices.settings(in: snapshot).hidden
                return overrides.count == 3 && hidden == [.deletedMessages]
            }
            let conversation = try await owner.read { snapshot throws(StoreFailure) in try ActivityLineChoices.conversation(room, in: snapshot) }
            let settings = try await owner.read { snapshot throws(StoreFailure) in try ActivityLineChoices.settings(in: snapshot) }
            await owner.release()

            // Assert
            #expect(conversation.overrides == [.joinsAndLeaves: .alwaysHide, .pins: .alwaysShow, .profileChanges: .alwaysHide])
            #expect(settings.hidden == [.deletedMessages])
            #expect(conversation.shows(.deletedMessages, under: settings) == false)
            #expect(conversation.shows(.pins, under: settings))
        }
    }

    /// Sends one edit as `sync.editSharedDocument` does, through device A's editor: read the latest document, merge, send
    /// the frozen request once (a refusal throws).
    private static func write(_ edit: SharedDocumentEdit, with editor: SharedDocumentEditor) async throws {
        let keyed = try KeyedDocumentEdit(edit)
        let latest = try await editor.fetchLatest(keyed.key, trace: .random())
        guard case .write(let write) = SharedDocumentMerge.merge(keyed, onto: latest, policy: .waitForUser) else {
            throw HarnessFailure.malformed(what: "activity line edit", reason: "no write after the merge")
        }
        try await editor.put(write, to: keyed.key, trace: .random())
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

    /// Logs Alice in on a second device with her password.
    private static func secondDevice(of net: NetFixture) async throws -> TestAccount {
        let body: JSONValue = [
            "type": "m.login.password", "identifier": ["type": "m.id.user", "user": .string(net.alice.userID.rawValue)],
            "password": .string(net.alice.password), "initial_device_display_name": "second mac",
        ]
        let root = try await net.server.request(RawAdminRequest(method: .post, path: "/_matrix/client/v3/login", body: body), as: nil)
            .requiring(status: 200..<300, path: "login").document().root
        return TestAccount(
            userID: net.alice.userID, deviceID: try DeviceId(try root.decode(String.self, at: "device_id")),
            accessToken: try root.decode(String.self, at: "access_token"), password: net.alice.password)
    }
}
