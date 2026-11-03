import FabricCore
import FabricJSON
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// DC 9.7's capabilities against tuwunel's authorization (CR-W12-53 (3), AA 6.5): for every room version from 1 to 12,
/// what `RoomCapabilities` predicts for an account is what the server then accepts or refuses.
@Suite(.serialized, .scratchDirectory) struct RoomCapabilitiesInteropTests {
    /// Bob (nio) creates a room of each version, invites Alice and Carol and sets the power levels (Alice 50, Carol 0;
    /// names 50, topics 75, written as a string where versions 1 to 9 allow one; other state 50; kick 60, ban 50, redact
    /// 50, invite 0; Bob 100, or a version 12 creator above every level). Alice's store ingests her initial sync, and her
    /// `RoomCapabilities` predicts nine actions: a message, the name, the topic, other state, an invite, removing Bob's
    /// message, raising her own level, kicking Carol and banning Carol. Alice then attempts each, in that order, and
    /// tuwunel accepts exactly the predicted ones (a 2xx answer) and refuses the others (403).
    @Test func roomCapabilitiesMatchTuwunelForEveryRoomVersion() async throws {
        try await TuwunelInstance.withInstance(InstanceVariant(suite: "room-capabilities")) { instance in
            // Arrange
            let alice = try await instance.registerUser(prefix: "alice")
            let bob = try await instance.registerUser(prefix: "bob")
            let carol = try await instance.registerUser(prefix: "carol")
            let dave = try await instance.registerUser(prefix: "dave")
            let nio = try await NioPeer.start(account: bob, homeserver: instance.baseURL)
            let advertised = try await instance.request(RawAdminRequest(method: .get, path: "/_matrix/client/v3/capabilities"), as: alice)
                .requiring(status: 200..<300, path: "capabilities").document().root.member("capabilities").member("m.room_versions").member("available")
            let available = Set(try advertised.members().map(\.key.rawValue))
            let versions = (1...12).map(String.init).filter(available.contains)
            var predicted: [String: [CapabilityAction: Prediction]] = [:]
            var answered: [String: [CapabilityAction: Prediction]] = [:]

            // Act
            for version in versions {
                let room = try await Self.room(version: version, nio: nio, instance: instance, alice: alice, bob: bob, carol: carol)
                let capabilities = try await Self.capabilities(of: alice, in: room, instance: instance, bob: bob)
                predicted[version] = try Self.predictions(capabilities, alice: alice, carol: carol, version: version, bob: bob)
                answered[version] = try await Self.attempts(in: room, version: version, instance: instance, alice: alice, bob: bob, carol: carol, dave: dave)
            }
            await nio.stop()

            // Assert
            for version in versions {
                #expect(predicted[version] == answered[version], "room version \(version)")
                #expect(predicted[version]?.count == CapabilityAction.allCases.count, "room version \(version)")
            }
            #expect(versions == (3...12).map(String.init))
            #expect(predicted["11"]?[.kickCarol] == .refused)
            #expect(predicted["11"]?[.banCarol] == .accepted)
        }
    }

    /// A room of `version` created by Bob with Alice and Carol joined, the power levels set by nio, and one message of
    /// Bob's to remove.
    private static func room(
        version: String, nio: NioPeer, instance: TuwunelInstance, alice: TestAccount, bob: TestAccount, carol: TestAccount
    ) async throws -> RoomCapabilityRoom {
        let created = try await nio.peer.send(
            "create_room",
            [
                "name": .string("Capabilities v\(version)"), "room_version": .string(version),
                "invite": [.string(alice.userID.rawValue), .string(carol.userID.rawValue)],
            ])
        let room = try created.decode(RoomId.self, at: "room_id")
        for account in [alice, carol] {
            _ = try await instance.request(RawAdminRequest(method: .post, path: "\(path(room))/join", body: [:]), as: account)
                .requiring(status: 200..<300, path: "join")
        }
        let levels = powerLevels(version: version, alice: alice, bob: bob, carol: carol)
        let set = try await nio.peer.send(
            "raw_request", ["method": "PUT", "path": .string("\(path(room))/state/m.room.power_levels/"), "body": levels])
        guard (200..<300).contains(Int(try set.member("status").int64())) else {
            throw RoomCapabilityFailure.setupRefused("power levels of version \(version): \(try set.member("body").string())")
        }
        let message = try await nio.sendText("remove me", to: room)
        return RoomCapabilityRoom(id: room, bobMessage: message)
    }

    /// The power levels Bob sets in a room of `version`.
    private static func powerLevels(version: String, alice: TestAccount, bob: TestAccount, carol: TestAccount) -> JSONValue {
        var users = JSONObject(members: [
            JSONObject.Member(key: JSONKey(alice.userID.rawValue), value: 50),
            JSONObject.Member(key: JSONKey(carol.userID.rawValue), value: 0),
        ])
        let number = Int(version) ?? 12
        if number < 12 {
            users[JSONKey(bob.userID.rawValue)] = 100
        }
        let topic: JSONValue = number <= 9 ? "75" : 75
        return [
            "users": .object(users), "users_default": 0, "events_default": 0, "state_default": 50, "ban": 50, "kick": 60, "redact": 50,
            "invite": 0, "events": ["m.room.name": 50, "m.room.topic": topic, "m.room.power_levels": 100],
        ]
    }

    /// Alice's capabilities in `room` after her store ingested her initial sync.
    private static func capabilities(
        of alice: TestAccount, in room: RoomCapabilityRoom, instance: TuwunelInstance, bob: TestAccount
    ) async throws -> RoomCapabilities {
        let scenario = RoomStateScenario(instance: instance, alice: alice, bob: bob, room: room.id)
        let store = try await InteropAccountStore.make()
        let ingest = RoomStateIngest(account: alice.userID)
        let initial = try await scenario.sync(since: nil, stateAfter: .requested)
        _ = try await store.write { txn throws(StoreFailure) in try ingest.apply(initial.delta, from: .stream(.skeleton(.initialLogin)), in: &txn) }
        let facts = RoomFacts(account: alice.userID)
        return try await store.readers.read { txn throws(StoreFailure) in try facts.capabilities(of: room.id, in: txn) }.value
    }

    /// What `capabilities` predicts for each action.
    private static func predictions(
        _ capabilities: RoomCapabilities, alice: TestAccount, carol: TestAccount, version: String, bob: TestAccount
    ) throws -> [CapabilityAction: Prediction] {
        let raised = try JSONDocument.parse(Array(raisedLevels(version: version, alice: alice, bob: bob, carol: carol).encoded()))
        let verdicts: [CapabilityAction: CapabilityVerdict] = [
            .message: capabilities.send(try EventType("m.room.message")),
            .name: capabilities.sendState(try EventType("m.room.name"), stateKey: ""),
            .topic: capabilities.sendState(try EventType("m.room.topic"), stateKey: ""),
            .otherState: capabilities.sendState(try EventType("org.fabric.capability"), stateKey: "k"),
            .inviteDave: capabilities.invite(.notAMember),
            .redactBob: capabilities.redact(.others),
            .raiseOwnLevel: capabilities.powerLevelChange(to: raised.root),
            .kickCarol: capabilities.kick(carol.userID),
            .banCarol: capabilities.ban(carol.userID),
        ]
        return verdicts.mapValues(Prediction.init)
    }

    /// The power levels with Alice raised to 60.
    private static func raisedLevels(version: String, alice: TestAccount, bob: TestAccount, carol: TestAccount) -> JSONValue {
        guard case .object(var levels) = powerLevels(version: version, alice: alice, bob: bob, carol: carol),
            case .object(var users) = levels["users"]
        else {
            return [:]
        }
        users[JSONKey(alice.userID.rawValue)] = 60
        levels["users"] = .object(users)
        return .object(levels)
    }

    /// Alice attempts every action in order; what tuwunel answered each.
    private static func attempts(
        in room: RoomCapabilityRoom, version: String, instance: TuwunelInstance, alice: TestAccount, bob: TestAccount, carol: TestAccount,
        dave: TestAccount
    ) async throws -> [CapabilityAction: Prediction] {
        let base = path(room.id)
        let requests: [(CapabilityAction, RawAdminRequest)] = [
            (.message, RawAdminRequest(method: .put, path: "\(base)/send/m.room.message/m-\(version)", body: ["msgtype": "m.text", "body": "hi"])),
            (.name, RawAdminRequest(method: .put, path: "\(base)/state/m.room.name/", body: ["name": "Renamed"])),
            (.topic, RawAdminRequest(method: .put, path: "\(base)/state/m.room.topic/", body: ["topic": "Topic"])),
            (.otherState, RawAdminRequest(method: .put, path: "\(base)/state/org.fabric.capability/k", body: ["v": 1])),
            (.inviteDave, RawAdminRequest(method: .post, path: "\(base)/invite", body: ["user_id": .string(dave.userID.rawValue)])),
            (
                .redactBob,
                RawAdminRequest(method: .put, path: "\(base)/redact/\(segment(room.bobMessage.rawValue))/r-\(version)", body: [:])
            ),
            (
                .raiseOwnLevel,
                RawAdminRequest(
                    method: .put, path: "\(base)/state/m.room.power_levels/",
                    body: raisedLevels(version: version, alice: alice, bob: bob, carol: carol))
            ),
            (.kickCarol, RawAdminRequest(method: .post, path: "\(base)/kick", body: ["user_id": .string(carol.userID.rawValue)])),
            (.banCarol, RawAdminRequest(method: .post, path: "\(base)/ban", body: ["user_id": .string(carol.userID.rawValue)])),
        ]
        var answers: [CapabilityAction: Prediction] = [:]
        for (action, request) in requests {
            let response = try await instance.request(request, as: alice)
            answers[action] = (200..<300).contains(response.status) ? .accepted : response.status == 403 ? .refused : .other(response.status)
        }
        return answers
    }

    /// The client API path of `room`.
    private static func path(_ room: RoomId) -> String {
        "/_matrix/client/v3/rooms/\(segment(room.rawValue))"
    }

    /// `text` as one percent-encoded path segment.
    private static func segment(_ text: String) -> String {
        let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return text.addingPercentEncoding(withAllowedCharacters: unreserved) ?? text
    }
}

/// The actions the test predicts and attempts.
private enum CapabilityAction: CaseIterable, Hashable, Sendable {
    /// `m.room.message`.
    case message
    /// `m.room.name`.
    case name
    /// `m.room.topic`.
    case topic
    /// Other state (`state_default`).
    case otherState
    /// Inviting a user who is not a member.
    case inviteDave
    /// Removing Bob's message.
    case redactBob
    /// Raising Alice's own level.
    case raiseOwnLevel
    /// Kicking Carol.
    case kickCarol
    /// Banning Carol.
    case banCarol
}

/// What Fabric predicted or tuwunel answered.
private enum Prediction: Hashable, Sendable {
    /// Allowed, or a 2xx answer.
    case accepted
    /// Denied, or a 403 answer.
    case refused
    /// Unknown to Fabric.
    case unknown
    /// Another status.
    case other(Int)

    /// The prediction of a verdict.
    init(_ verdict: CapabilityVerdict) {
        switch verdict {
        case .allowed: self = .accepted
        case .denied: self = .refused
        case .unknown: self = .unknown
        }
    }
}

/// One room of the test.
private struct RoomCapabilityRoom: Sendable {
    /// The room.
    let id: RoomId
    /// Bob's message Alice tries to remove.
    let bobMessage: EventId
}

/// Why the test's setup stopped.
private enum RoomCapabilityFailure: Error {
    /// The server refused a setup step.
    case setupRefused(String)
}
