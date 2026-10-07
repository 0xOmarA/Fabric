import FabricCore
import FabricJSON
import FabricTestHarness
import Foundation

/// Account preparation for PN's system scenarios: users registered and configured at tuwunel before Fabric signs
/// them in, so push rules and rooms that a scenario depends on are part of the account's first sync and never race
/// the messages under test.
extension SystemScenario {
    /// Registers a user at the server without signing it in anywhere.
    func registerUser(_ prefix: String) async throws -> TestAccount {
        try await instance.registerUser(prefix: prefix)
    }

    /// Signs `user` in as an account of the root through `host` (with the proxy as homeserver) and waits until `host`
    /// owns it and committed its first sync batch.
    func provision(_ user: TestAccount, through host: SystemHost) async throws -> SystemAccount {
        let account = try await host.provision(user, homeserver: homeserver)
        try await host.waitForOwning(account.key)
        try await waitForFirstBatch(of: account, through: host)
        return account
    }

    /// Registers, signs in and waits for the first batch: the common start of a scenario.
    func signedIn(_ prefix: String, through host: SystemHost) async throws -> SystemAccount {
        try await provision(try await registerUser(prefix), through: host)
    }

    /// Waits until `account`'s store, read through `host`, holds a sync position.
    func waitForFirstBatch(of account: SystemAccount, through host: SystemHost, timeout: Duration = .seconds(90)) async throws {
        try await eventually("the first batch of \(account.user.userID.rawValue) is committed", timeout: timeout, interval: .milliseconds(100)) {
            (try? await host.syncToken(of: account.key)) != nil
        }
    }

    /// Waits until `event` is placed in `account`'s main sequence, read through `host`: the ledger evaluated it in the
    /// same transaction (PN 1.7.3), so its notification decision is committed.
    func waitForPlaced(_ events: [EventId], account: SystemAccount, through host: SystemHost, timeout: Duration = .seconds(90)) async throws {
        try await eventually("\(events.count) events are placed", timeout: timeout, interval: .milliseconds(100)) {
            let states = (try? await host.eventStates(events, account: account.key)) ?? []
            return states.count == events.count && states.allSatisfy { $0.placements >= 1 }
        }
    }

    /// Sends `content` as `type` into `room` directly at the server as `user` (unencrypted); returns the event ID.
    @discardableResult
    func sendDirect(_ type: String, _ content: JSONValue, to room: RoomId, as user: TestAccount) async throws -> EventId {
        let transaction = UUID().uuidString
        let response = try await instance.request(
            RawAdminRequest(method: .put, path: "/_matrix/client/v3/rooms/\(room.rawValue)/send/\(type)/\(transaction)", body: content), as: user
        ).requiring(status: 200..<300, path: "send")
        return try response.document().root.decode(EventId.self, at: "event_id")
    }

    /// Sends state `content` of `type` with `stateKey` into `room` as `user`; returns the event ID.
    @discardableResult
    func sendState(_ type: String, stateKey: String = "", _ content: JSONValue, to room: RoomId, as user: TestAccount) async throws -> EventId {
        let response = try await instance.request(
            RawAdminRequest(method: .put, path: "/_matrix/client/v3/rooms/\(room.rawValue)/state/\(type)/\(stateKey)", body: content), as: user
        ).requiring(status: 200..<300, path: "state")
        return try response.document().root.decode(EventId.self, at: "event_id")
    }

    /// `count` plain group rooms named `<prefix> <index>`, each created by `creator` with `members` joined.
    func groupRooms(_ count: Int, named prefix: String, by creator: TestAccount, members: [TestAccount]) async throws -> [RoomId] {
        var rooms: [RoomId] = []
        for index in 0..<count {
            rooms.append(try await groupRoom(named: "\(prefix) \(index)", by: creator, members: members))
        }
        return rooms
    }

    /// A plain group room `creator` creates with `members` invited and joined at the server.
    func groupRoom(named name: String, by creator: TestAccount, members: [TestAccount]) async throws -> RoomId {
        let created = try await instance.request(
            RawAdminRequest(
                method: .post, path: "/_matrix/client/v3/createRoom",
                body: ["name": .string(name), "preset": "private_chat", "invite": .array(members.map { .string($0.userID.rawValue) })]),
            as: creator
        ).requiring(status: 200..<300, path: "createRoom")
        let room = try created.document().root.decode(RoomId.self, at: "room_id")
        for member in members {
            try await join(room, user: member)
        }
        return room
    }
}

/// Push rules written at the server as the user (spec `pushrules.yaml`), the way another client of the user changes
/// them: Fabric learns them from `m.push_rules` account data in its sync, like any change made elsewhere.
enum PushRules {
    /// Adds a content rule that highlights messages containing `keyword`.
    static func keyword(_ keyword: String, for user: TestAccount, in scenario: SystemScenario) async throws {
        try await put(
            "content", "kw-\(keyword)",
            ["pattern": .string(keyword), "actions": ["notify", ["set_tweak": "highlight"], ["set_tweak": "sound", "value": "default"]]],
            for: user, in: scenario)
    }

    /// Mutes `room`: an override rule matching its ID with no actions, which beats every default rule.
    static func mute(_ room: RoomId, for user: TestAccount, in scenario: SystemScenario) async throws {
        try await put(
            "override", "mute-\(abs(room.rawValue.hashValue))",
            ["conditions": [["kind": "event_match", "key": "room_id", "pattern": .string(room.rawValue)]], "actions": []], for: user, in: scenario)
    }

    /// Enables or disables the master rule (`.m.rule.master`), which silences everything while enabled.
    static func master(enabled: Bool, for user: TestAccount, in scenario: SystemScenario) async throws {
        _ = try await scenario.instance.request(
            RawAdminRequest(method: .put, path: "/_matrix/client/v3/pushrules/global/override/.m.rule.master/enabled", body: ["enabled": .bool(enabled)]),
            as: user
        ).requiring(status: 200..<300, path: "pushrules enabled")
    }

    /// Enables or disables a server-default rule of `kind`.
    static func setEnabled(_ ruleID: String, kind: String, enabled: Bool, for user: TestAccount, in scenario: SystemScenario) async throws {
        _ = try await scenario.instance.request(
            RawAdminRequest(method: .put, path: "/_matrix/client/v3/pushrules/global/\(kind)/\(ruleID)/enabled", body: ["enabled": .bool(enabled)]),
            as: user
        ).requiring(status: 200..<300, path: "pushrules enabled")
    }

    /// Writes rule `ruleID` of `kind` with `body`.
    static func put(_ kind: String, _ ruleID: String, _ body: JSONValue, for user: TestAccount, in scenario: SystemScenario) async throws {
        _ = try await scenario.instance.request(
            RawAdminRequest(method: .put, path: "/_matrix/client/v3/pushrules/global/\(kind)/\(ruleID)", body: body), as: user
        ).requiring(status: 200..<300, path: "pushrules")
    }

    /// The whole push rule set the server holds for `user`.
    static func ruleset(of user: TestAccount, in scenario: SystemScenario) async throws -> JSONDocument {
        try await scenario.instance.request(RawAdminRequest(method: .get, path: "/_matrix/client/v3/pushrules/"), as: user)
            .requiring(status: 200..<300, path: "pushrules").document()
    }
}
