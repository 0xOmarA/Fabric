import FabricAPI
import FabricAccount
import FabricAgentAccess
import FabricCore
@testable import FabricHostKit
import FabricJSON
import FabricMCP
import FabricRuntime
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestServer
import FabricTestTime
import FabricWork
import Testing

/// The control lines and probes of agent access 17.3 that answer what waits for the user, change files as another
/// process would, and count work (W12.7e's part, CR-W12-109), each driven through the host's controller over a composed
/// app host that owns Alice's account: Review through `AccessGrantWriter`, the authentication and parked-intent sheets'
/// writers over an account operation the homeserver answers with a UIA challenge, a registered `NeedsUserAnswer` of
/// either form, account data through the engine's writer, swapped step bodies, and the `accessWork` and
/// `bridgeTransfers` probes over the composed server.
@Suite(.scratchDirectory)
struct HostAgentAccessAnswerTests {
    /// `POST /delete_devices`.
    private static let deleteDevices = RequestPattern(.post, "/_matrix/client/v3/delete_devices")
    /// Alice's `m.recent_emoji` document, as the client's requests name it.
    private static let recentEmoji = "/_matrix/client/v3/user/%40alice%3Afabric.test/account_data/m.recent_emoji"
    /// The server's challenge: the password stage, session `S1`.
    private static let challenge = ServerResponse.json(status: 401, ["flows": [["stages": ["m.login.password"]]], "params": [:], "session": "S1"])

    /// Review on "New abilities to review" (4.2): a Read and send grant approved when its scope offered only reading and
    /// conversing consents, once reviewed, to every class Read and send admits now, which is every action class of 4.2's
    /// table (three of them with a Fabric-side step), and nothing else of it changes.
    @Test func reviewExtendsConsentedClassesToEveryClassTheScopeAdmits() async throws {
        // Arrange
        let world = try await CompositionWorld.start(named: "answers-review")
        let serving = try await world.serve()
        _ = try await world.approvedConnection(on: serving, scope: "readAndSend")
        let record = try await world.controller.clientRecord(named: CompositionWorld.client)
        var grants = try await world.controller.currentGrants(of: record.identity.key)
        let approved = try #require(grants[world.account])
        grants[world.account] = GrantBody(
            scope: approved.scope, options: approved.options, consentedClasses: [.read, .converse], grantedAt: approved.grantedAt)
        try await world.controller.write(grants, of: record, line: "an older release's approval")
        let before = try await world.controller.currentGrants(of: record.identity.key)[world.account]

        // Act
        let reviewed = await world.send("reviewAgentClient", ["client": .string(CompositionWorld.client)])
        let after = try await world.controller.currentGrants(of: record.identity.key)[world.account]
        await world.stop(serving)

        // Assert
        #expect(reviewed[member: "ok"] == true)
        #expect(before?.consentedClasses == [.read, .converse])
        #expect(after?.consentedClasses == Set(ActionClass.allCases))
        #expect(after?.scope == .readAndSend)
        #expect(after?.options == approved.options)
    }

    /// `answerUIA` answers the challenge a parked account operation waits on through `account.provideInteractiveAuth`:
    /// the engine sends the request again, now carrying the password stage for the server's session.
    @Test func answerUIAGivesTheParkedOperationThePasswordStage() async throws {
        // Arrange
        let world = try await CompositionWorld.start(named: "answers-uia")
        let operation = try await Self.parkedDeletion(in: world)

        // Act
        let answered = await world.send("answerUIA", ["account": .string(world.account.rawValue), "operation": .string(operation), "password": "secret-pw"])
        try await world.settle()
        let requests = world.host.server.exchanges(matching: Self.deleteDevices)
        await world.stopRuntime()

        // Assert
        #expect(answered[member: "ok"] == true)
        #expect(requests.count == 2)
        let auth = Self.body(requests.last)[member: "auth"]
        #expect(auth[member: "type"] == "m.login.password")
        #expect(auth[member: "session"] == "S1")
        #expect(auth[member: "password"] == "secret-pw")
    }

    /// `answerParkedIntent` with `cancel` cancels the parked operation's intent in the owner's writer: nothing is sent
    /// again and no live intent of the kind is left.
    @Test func answerParkedIntentCancelsTheParkedOperation() async throws {
        // Arrange
        let world = try await CompositionWorld.start(named: "answers-parked")
        let operation = try await Self.parkedDeletion(in: world)
        let before = Self.kinds(await world.send("probe", ["account": .string(world.account.rawValue), "probe": "intents"]))

        // Act
        let answered = await world.send("answerParkedIntent", ["account": .string(world.account.rawValue), "operation": .string(operation), "answer": "cancel"])
        try await world.settle()
        let after = Self.kinds(await world.send("probe", ["account": .string(world.account.rawValue), "probe": "intents"]))
        let requests = world.host.server.count(matching: Self.deleteDevices)
        await world.stopRuntime()

        // Assert
        #expect(answered[member: "result"][member: "outcome"] == "cancelled")
        #expect(before.contains("account.deleteDevices"))
        #expect(!after.contains("account.deleteDevices"))
        #expect(requests == 1)
    }

    /// `answerNeedsUser` reads the operation's status with the server's kinds: a UIA park's registered answer is the
    /// authentication sheet, so `answer.password` reaches the server with the operation's next attempt.
    @Test func answerNeedsUserGivesAUIAParkToTheAuthenticationSheet() async throws {
        // Arrange
        let world = try await CompositionWorld.start(named: "answers-needs-uia")
        let kinds = try DeleteDevicesProbe.table()
        let serving = try await world.serve { $0.replacing(kinds: kinds) }
        let operation = try await Self.parkedDeletion(in: world)

        // Act
        let answered = await world.send(
            "answerNeedsUser", ["account": .string(world.account.rawValue), "operation": .string(operation), "answer": ["password": "secret-pw"]])
        try await world.settle()
        let requests = world.host.server.exchanges(matching: Self.deleteDevices)
        await world.stop(serving)

        // Assert
        #expect(answered[member: "result"][member: "answered"] == "accountOperation")
        #expect(requests.count == 2)
        #expect(Self.body(requests.last)[member: "auth"][member: "password"] == "secret-pw")
    }

    /// `answerNeedsUser` submits the kind its registration names for a `.command` answer, with `answer.payload`: a
    /// pending operation whose (test-only) registration waits on a record sheet that submits `sync.editSharedDocument`
    /// gets that edit submitted, and the owner imports and runs it, so the server receives the document's one write and
    /// keeps it.
    @Test func answerNeedsUserSubmitsTheRegisteredCommand() async throws {
        // Arrange
        let world = try await CompositionWorld.start(named: "answers-needs-command")
        let kinds = try DeleteDevicesRecordProbe.table()
        let serving = try await world.serve { $0.replacing(kinds: kinds) }
        let operation = try await Self.submitDeletion(in: world)
        try await world.settle()
        let documents = AccountDataRoute.install(on: world.host.server)
        let payload: JSONValue = ["edit": ["recentEmoji", ["used", "🎉"]]]

        // Act
        let answered = await world.send(
            "answerNeedsUser", ["account": .string(world.account.rawValue), "operation": .string(operation), "answer": ["payload": payload]])
        try await world.settle()
        let writes = world.host.server.count(matching: RequestPattern(.put, Self.recentEmoji))
        let kept = documents.document(at: Self.recentEmoji)
        await world.stop(serving)

        // Assert
        #expect(answered[member: "result"][member: "kind"] == "sync.editSharedDocument")
        #expect(writes == 1)
        #expect(kept?[member: "recent_emoji"][0][member: "emoji"] == "🎉")
    }

    /// `writeAccountData` writes global account data through `sync.editSharedDocument`: the owner fetches the latest
    /// document, sends `m.recent_emoji` with the line's emoji once, reads it back and is done.
    @Test func writeAccountDataWritesGlobalAccountDataThroughTheEngine() async throws {
        // Arrange
        let world = try await CompositionWorld.start(named: "answers-account-data")
        let documents = AccountDataRoute.install(on: world.host.server)

        // Act
        let written = await world.send("writeAccountData", ["account": .string(world.account.rawValue), "type": "m.recent_emoji"])
        try await world.settle()
        let writes = world.host.server.count(matching: RequestPattern(.put, Self.recentEmoji))
        let kept = documents.document(at: Self.recentEmoji)
        await world.stopRuntime()

        // Assert
        #expect(written[member: "ok"] == true)
        #expect(writes == 1)
        #expect(kept?[member: "recent_emoji"][0][member: "emoji"] == "👍")
    }

    /// `writeAccountData` with a room writes room account data through `sync.editSharedDocument`: the owner tags the
    /// joined room `u.fabric.host` with one write.
    @Test func writeAccountDataWritesRoomAccountDataThroughTheEngine() async throws {
        // Arrange
        let world = try await CompositionWorld.start(named: "answers-room-data")
        try await world.syncs.answerNext(with: CompositionWorld.joinedRoom(next: "s2"))
        try await world.settle()
        let documents = AccountDataRoute.install(on: world.host.server)
        let tags = "/_matrix/client/v3/user/%40alice%3Afabric.test/rooms/%21room%3Afabric.test/tags"

        // Act
        let written = await world.send("writeAccountData", ["account": .string(world.account.rawValue), "type": "m.tag", "room": "!room:fabric.test"])
        try await world.settle()
        let writes = world.host.server.count(matching: RequestPattern(.put, tags + "/u.fabric.host"))
        let kept = documents.tagNames(at: tags)
        await world.stopRuntime()

        // Assert
        #expect(written[member: "ok"] == true)
        #expect(writes == 1)
        #expect(kept == ["u.fabric.host"])
    }

    /// `swapStepBodies` swaps two `access_step` rows' sealed bodies and keeps the rest of each row.
    @Test func swapStepBodiesSwapsTheSealedBodiesOfTwoRows() async throws {
        // Arrange
        let world = try await CompositionWorld.start(named: "answers-swap")
        let store = world.host.environment.agentStore
        let first = try await store.insertAccessStep(try Self.step(0x01, body: 0xA1, account: world.account))
        let second = try await store.insertAccessStep(try Self.step(0x02, body: 0xB2, account: world.account))

        // Act
        let swapped = await world.send(
            "swapStepBodies", ["first": .string(Hexadecimal.encode(first.id.bytes)), "second": .string(Hexadecimal.encode(second.id.bytes))])
        let firstAfter = try await store.accessStep(first.id)
        let secondAfter = try await store.accessStep(second.id)
        await world.stopRuntime()

        // Assert
        #expect(swapped[member: "ok"] == true)
        #expect(firstAfter?.body == second.body)
        #expect(secondAfter?.body == first.body)
        #expect(firstAfter?.command == first.command)
        #expect(secondAfter?.state == second.state)
    }

    /// The `accessWork` probe (the acceptance test of W12.7e's row): a call of a tool reading one row of Alice's store
    /// reports one statement, that statement's steps (what `SELECT 1` takes on her store) and one row there and nothing
    /// in Bob's, and a `tools/list` reports one catalog read and one grant-set read and nothing from any store; each
    /// reading counts since the probe's last read. The catalog leaves out the account-gated tools, whose listing reads
    /// the account's server facts from its store.
    @Test func accessWorkCountsStatementsRowsAndCatalogReads() async throws {
        // Arrange
        let world = try await CompositionWorld.start(named: "answers-access-work")
        let bob = try await world.provision("@bob:fabric.test", device: "BOBDEV")
        try await world.settle()
        let serving = try await world.serve { $0.replacing(catalog: HostTestTools.entriesListedWithoutFacts) }
        let connection = try await world.approvedConnection(on: serving, scope: "read").client
        guard case .readers(let readers) = await world.access.readers(for: world.account) else {
            Issue.record("Alice's store has no readers")
            return
        }
        let selectOneSteps = try await readers.read { snapshot throws(StoreFailure) -> Int64 in
            _ = try snapshot.query(OneRowQuery.one, NoBindings())
            return snapshot.statementSteps
        }.value
        _ = await world.send("probe", ["probe": "accessWork"])

        // Act
        let read = await connection.call(8, "test_read_one_row", #"{"account":"@alice:fabric.test"}"#)
        try await world.settle()
        let afterCall = await world.send("probe", ["probe": "accessWork"])
        _ = await connection.request(9, #"{"jsonrpc":"2.0","id":9,"method":"tools/list","params":{}}"#)
        try await world.settle()
        let afterList = await world.send("probe", ["probe": "accessWork"])
        await world.stop(serving)

        // Assert
        #expect(read[member: "result"][member: "structuredContent"][member: "value"] == 1)
        #expect(selectOneSteps > 0)
        let expected: [String: JSONValue] = [
            world.account.rawValue: ["account": .string(world.account.rawValue), "statements": 1, "statementSteps": .number(JSONNumber(selectOneSteps)), "rows": 1],
            bob.rawValue: ["account": .string(bob.rawValue), "statements": 0, "statementSteps": 0, "rows": 0],
        ]
        #expect(afterCall[member: "result"][member: "stores"] == .array(expected.keys.sorted().compactMap { expected[$0] }))
        #expect(afterList[member: "result"][member: "catalogReads"] == 1)
        #expect(afterList[member: "result"][member: "grantSetReads"] == 1)
        #expect(
            Self.elements(afterList[member: "result"][member: "stores"]).allSatisfy {
                $0[member: "statements"] == 0 && $0[member: "statementSteps"] == 0 && $0[member: "rows"] == 0
            })
    }

    /// The `bridgeTransfers` probe lists what the server's relays noted, oldest first, with sizes and refusals and no
    /// byte of a file.
    @Test func bridgeTransfersListsTheNotedStatsAndReads() async throws {
        // Arrange
        let world = try await CompositionWorld.start(named: "answers-transfers")
        let serving = try await world.serve()
        serving.service.transfers.note(BridgeTransferRecord(connection: 3, path: "/Users/alice/a.txt", transfer: .stat(.bytes(12))))
        serving.service.transfers.note(BridgeTransferRecord(connection: 3, path: "/Users/alice/b.txt", transfer: .read(.refused(.changed))))

        // Act
        let probed = await world.send("probe", ["probe": "bridgeTransfers"])
        await world.stop(serving)

        // Assert
        #expect(
            probed[member: "result"][member: "transfers"] == [
                ["bytes": 12, "connection": 3, "end": "bytes", "kind": "stat", "path": "/Users/alice/a.txt"],
                ["connection": 3, "end": "refused", "kind": "read", "path": "/Users/alice/b.txt", "refusal": "changed"],
            ])
    }

    // MARK: - Support

    /// Submits Alice's deletion of a device, answers its request with the server's UIA challenge and waits until the
    /// intent parked; answers the operation's hex. The probe tests read it too.
    static func parkedDeletion(in world: CompositionWorld) async throws -> String {
        let operation = try await submitDeletion(in: world)
        try await world.settle()
        let paths = world.host.server.exchanges.map { "\($0.request.method) \($0.request.path) \($0.disposition)" }
        try #require(world.host.server.answer(deleteDevices, with: challenge) != nil, "requests: \(paths)")
        try await world.settle()
        return operation
    }

    /// Submits Alice's deletion of device `OLDDEV` as the Settings pane does, her server answering that it has no OAuth
    /// server and no capability restricting it, so the sign-out is native; answers the command's hex.
    private static func submitDeletion(in world: CompositionWorld) async throws -> String {
        world.host.server.answerAlways(
            RequestPattern(.get, "/_matrix/client/v1/auth_metadata"), with: .response(.matrixError(status: 404, errcode: "M_UNRECOGNIZED", message: "none")))
        world.host.server.answerAlways(RequestPattern(.get, "/_matrix/client/v3/capabilities"), with: .response(.ok(["capabilities": [:]])))
        world.host.server.answerAlways(RequestPattern(.get, "/_matrix/client/versions"), with: .response(.ok(["versions": ["v1.11"]])))
        let command = try Command(
            AccountOperationCommand(DeleteDevicesOperation(devices: [try DeviceId("OLDDEV")])), lane: .serial(.accountSecurity), origin: .ui)
        _ = try await world.controller.submitToInbox(command, of: world.account)
        return Hexadecimal.encode(command.id.bytes)
    }

    /// The JSON body of `exchange`'s request, `.null` without one.
    private static func body(_ exchange: ServerExchange?) -> JSONValue {
        guard case .bytes(let bytes)? = exchange?.request.body else {
            return .null
        }
        return (try? JSONDocument.parse(bytes).root.value()) ?? .null
    }

    /// The kinds of an `intents` probe's answer.
    private static func kinds(_ answer: JSONValue) -> [JSONValue] {
        elements(answer[member: "result"][member: "intents"]).map { $0[member: "kind"] }
    }

    /// The elements of an array value, none for anything else.
    private static func elements(_ value: JSONValue) -> [JSONValue] {
        guard case .array(let elements) = value else {
            return []
        }
        return elements
    }

    /// A pending step row of `account` whose id and command start with `id` and whose sealed body is `body` repeated.
    private static func step(_ id: UInt8, body: UInt8, account: AccountKey) throws -> AccessStepRow {
        AccessStepRow(
            id: try StepID(bytes: Array(repeating: id, count: 16)), client: try ClientKey(bytes: Array(repeating: 0xC1, count: 16)), account: account,
            kind: try StepKindName("joining"), tool: try CommandTag("join_conversation"), arguments: try ArgumentDigest(bytes: Array(repeating: id, count: 32)),
            command: try CommandID(bytes: Array(repeating: id, count: 16)), state: .pending, body: SealedStepBody(bytes: Array(repeating: body, count: 48)),
            expiresAt: ServerInstant(milliseconds: 1_793_005_200_000))
    }
}
