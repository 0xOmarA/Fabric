import Foundation

import FabricCore
import FabricJSON
import FabricProtocol
import FabricTestHarness

/// The tuwunel side of the redaction differential test (DC 20.2): a nio user creates rooms of each version
/// tuwunel can create, sends events whose content exercises every rule of the redaction algorithms, redacts
/// them, and reads each event back from tuwunel before and after its redaction.
///
/// Rooms are created and events redacted by nio, the independent client; state events, custom message
/// events and the guest's joins go through raw HTTP with the users' tokens, because the base nio peer has no
/// command for them. Events are read with raw `GET /rooms/{roomId}/event/{eventId}`, so the bytes compared
/// are tuwunel's own. tuwunel strips `join_authorised_via_users_server` from member content a client sends,
/// so the version 8+ member rule is exercised by the guest's join through a `restricted` join rule, for
/// which tuwunel itself writes the key.
struct RedactionScenario {
    /// The server.
    let instance: TuwunelInstance
    /// The user who creates the rooms and sends and redacts everything.
    let account: TestAccount
    /// The nio client acting as `account`.
    let nio: NioPeer
    /// A second user, a member of `lobby`, who joins version 8+ rooms through their `restricted` join rule.
    let guest: TestAccount
    /// The room whose members may join the version 8+ rooms.
    let lobby: RoomId

    /// Registers the guest, creates the lobby through nio and lets the guest join it.
    static func start(instance: TuwunelInstance, account: TestAccount, nio: NioPeer) async throws -> RedactionScenario {
        let guest = try await instance.registerUser(prefix: "guest")
        let lobby = try await nio.createRoom(name: "lobby")
        try await nio.invite(guest.userID, to: lobby)
        let path = "/_matrix/client/v3/rooms/\(segment(lobby.rawValue))/join"
        _ = try await instance.request(RawAdminRequest(method: .post, path: path, body: [:]), as: guest).requiring(status: 200..<300, path: path)
        return RedactionScenario(instance: instance, account: account, nio: nio, guest: guest, lobby: lobby)
    }

    /// Creates a room of `version` through nio.
    func createRoom(version: KnownRoomVersion) async throws -> RoomId {
        let result = try await nio.peer.send("create_room", ["room_version": .string(version.rawValue)])
        return try result.decode(RoomId.self, at: "room_id")
    }

    /// Sends a text message through nio.
    func sendText(_ body: String, to room: RoomId) async throws -> EventId {
        try await nio.sendText(body, to: room)
    }

    /// Redacts `event` through nio and returns the redaction's event ID.
    func redact(_ event: EventId, in room: RoomId) async throws -> EventId {
        let result = try await nio.peer.send("redact", ["room": .string(room.rawValue), "event_id": .string(event.rawValue), "reason": "differential"])
        return try result.decode(EventId.self, at: "event_id")
    }

    /// Sets a state event and returns its event ID.
    func putState(_ type: String, stateKey: String, content: JSONValue, in room: RoomId) async throws -> EventId {
        let path = "/_matrix/client/v3/rooms/\(Self.segment(room.rawValue))/state/\(Self.segment(type))/\(Self.segment(stateKey))"
        return try await eventId(of: RawAdminRequest(method: .put, path: path, body: content))
    }

    /// Sends a message event of any type and returns its event ID.
    func send(_ type: String, content: JSONValue, in room: RoomId) async throws -> EventId {
        let path = "/_matrix/client/v3/rooms/\(Self.segment(room.rawValue))/send/\(Self.segment(type))/\(UUID().uuidString)"
        return try await eventId(of: RawAdminRequest(method: .put, path: path, body: content))
    }

    /// Joins `room` as the guest.
    func joinAsGuest(_ room: RoomId) async throws {
        let path = "/_matrix/client/v3/rooms/\(Self.segment(room.rawValue))/join"
        _ = try await instance.request(RawAdminRequest(method: .post, path: path, body: [:]), as: guest).requiring(status: 200..<300, path: path)
    }

    /// The event ID of the room's current state event of `type` and `stateKey`.
    func stateEventId(_ type: String, stateKey: String, in room: RoomId) async throws -> EventId {
        let path = "/_matrix/client/v3/rooms/\(Self.segment(room.rawValue))/state"
        let document = try await instance.request(RawAdminRequest(method: .get, path: path), as: account)
            .requiring(status: 200..<300, path: path).document()
        let match = try document.root.elements().first {
            (try? $0.decode(String.self, at: "type")) == type && (try? $0.decode(String.self, at: "state_key")) == stateKey
        }
        guard let match else {
            throw HarnessFailure.malformed(what: "room state", reason: "no \(type) with state key \(stateKey)")
        }
        return try match.decode(EventId.self, at: "event_id")
    }

    /// The event as tuwunel serves it now.
    func event(_ event: EventId, in room: RoomId) async throws -> JSONDocument {
        let path = "/_matrix/client/v3/rooms/\(Self.segment(room.rawValue))/event/\(Self.segment(event.rawValue))"
        return try await instance.request(RawAdminRequest(method: .get, path: path), as: account)
            .requiring(status: 200..<300, path: path).document()
    }

    /// Sends `request` as the user and returns the `event_id` of the answer.
    private func eventId(of request: RawAdminRequest) async throws -> EventId {
        try await instance.request(request, as: account).requiring(status: 200..<300, path: request.path).document().root
            .decode(EventId.self, at: "event_id")
    }

    /// One percent-encoded path segment (only unreserved characters stay literal, so `$`, `+`, `/` and `:`
    /// of event and room IDs are encoded).
    private static func segment(_ text: String) -> String {
        let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return text.addingPercentEncoding(withAllowedCharacters: unreserved) ?? text
    }
}

/// One event of the scenario: what it exercises, where it is and its original form.
struct RedactionSubject: Sendable {
    /// What rule the event exercises.
    let label: String
    /// The room.
    let room: RoomId
    /// The event.
    let event: EventId
    /// The event as served before its redaction.
    let original: JSONDocument
}

/// The comparison of Fabric's redacted form with tuwunel's for one event under one version's rules.
struct RedactionComparison: Sendable, Equatable {
    /// The subject's label and the version whose rules were applied.
    let label: String
    /// Canonical JSON of `RoomVersionRules.redact` applied to the original.
    let fabric: String
    /// Canonical JSON of the event tuwunel serves after the redaction, without `unsigned` (and without the
    /// top-level `redacts` copy servers add to version 11+ redaction events for older clients, spec v11
    /// "Moving the `redacts` property").
    let tuwunel: String

    /// Compares `subject` under `rules` with the redacted form `served`.
    static func compare(_ subject: RedactionSubject, served: JSONDocument, rules: RoomVersionRules) throws -> RedactionComparison {
        let fabric = try CanonicalJSON.encode(try rules.redact(subject.original.root))
        let isRedaction = (try? served.root.decode(String.self, at: "type")) == "m.room.redaction"
        let compatibilityCopy: [JSONKey] = isRedaction && rules.redactsLocation == .content ? ["redacts"] : []
        let tuwunel = try CanonicalJSON.encode(served.root, strictness: .strict, excludingTopLevelKeys: ["unsigned"] + compatibilityCopy)
        return RedactionComparison(
            label: "\(subject.label) under v\(rules.version.rawValue)", fabric: String(decoding: fabric, as: UTF8.self),
            tuwunel: String(decoding: tuwunel, as: UTF8.self))
    }
}

/// The served form of a redacted event.
extension JSONDocument {
    /// Whether tuwunel marks the event redacted (`unsigned.redacted_because`), which proves the redaction was
    /// applied before the comparison.
    var carriesRedactedBecause: Bool {
        root["unsigned"]?["redacted_because"] != nil
    }

    /// The top-level `redacts` of a served redaction event, when present.
    var topLevelRedacts: String? {
        try? root.decode(String.self, at: "redacts")
    }

    /// `content.redacts` of a served redaction event, when present.
    var contentRedacts: String? {
        root["content"].flatMap { try? $0.decode(String.self, at: "redacts") }
    }
}

/// The events of one room of the scenario.
extension RedactionScenario {
    /// The versions tuwunel creates rooms of (`STABLE_ROOM_VERSIONS` plus the unstable 3 to 5 it allows by
    /// default); it refuses 1 and 2.
    static let creatableVersions: [KnownRoomVersion] = [.v3, .v4, .v5, .v6, .v7, .v8, .v9, .v10, .v11, .v12]

    /// The versions whose rules are checked against a room of `version`: the room's own, and for version 3
    /// also versions 1 and 2, which use the same redaction algorithm (`v1-redactions`) but cannot be created
    /// on tuwunel.
    static func rulesChecked(in version: KnownRoomVersion) -> [RoomVersionRules] {
        version == .v3 ? [KnownRoomVersion.v1.rules, KnownRoomVersion.v2.rules, version.rules] : [version.rules]
    }

    /// Creates a room of `version` and sends one event per redaction rule, each read back before it is
    /// redacted. The power levels event comes last, so redacting it cannot affect the others. The create
    /// event is not among them: tuwunel refuses to redact it ("Redacting m.room.create is not safe").
    func prepareSubjects(version: KnownRoomVersion) async throws -> [RedactionSubject] {
        let room = try await createRoom(version: version)
        let user = JSONValue.string(account.userID.rawValue)
        var subjects: [RedactionSubject] = []
        func add(_ label: String, _ event: EventId) async throws {
            subjects.append(
                RedactionSubject(label: "\(label) in v\(version.rawValue)", room: room, event: event, original: try await self.event(event, in: room)))
        }
        try await add("message", try await sendText("secret words", to: room))
        try await add("custom message", try await send("org.fabric.custom", content: ["x": "y", "n": 1], in: room))
        try await add("topic", try await putState("m.room.topic", stateKey: "", content: ["topic": "hidden"], in: room))
        try await add("custom state", try await putState("org.fabric.state", stateKey: "k", content: ["a": 1, "nested": ["b": [1, 2]]], in: room))
        try await add(
            "history visibility",
            try await putState("m.room.history_visibility", stateKey: "", content: ["history_visibility": "shared", "extra": "x"], in: room))
        let restricted = version.rules.features.contains(.restrictedJoinRule)
        try await add(
            "join rules",
            try await putState(
                "m.room.join_rules", stateKey: "",
                content: [
                    "join_rule": restricted ? "restricted" : "invite", "allow": [["type": "m.room_membership", "room_id": .string(lobby.rawValue)]],
                    "extra": "x",
                ], in: room))
        if restricted {
            try await joinAsGuest(room)
            try await add("restricted join", try await stateEventId("m.room.member", stateKey: guest.userID.rawValue, in: room))
        }
        try await add(
            "aliases",
            try await putState("m.room.aliases", stateKey: instance.serverName, content: ["aliases": ["#alias:fabric.test"], "extra": 1], in: room))
        try await add(
            "member",
            try await putState(
                "m.room.member", stateKey: account.userID.rawValue,
                content: [
                    "membership": "join", "displayname": "Alice", "avatar_url": "mxc://fabric.test/avatar", "join_authorised_via_users_server": user,
                    "third_party_invite": ["display_name": "alice", "signed": ["mxid": user, "token": "tok", "signatures": [:]]], "reason": "profile",
                ], in: room))
        let target = try await sendText("to be redacted", to: room)
        try await add("redaction", try await redact(target, in: room))
        let users: JSONValue =
            version.rules.creatorPrivilege == .aboveEveryInteger
            ? ["@bob:fabric.test": 50] : .object(JSONObject(members: [.init(key: JSONKey(account.userID.rawValue), value: 100), .init(key: "@bob:fabric.test", value: 50)]))
        try await add(
            "power levels",
            try await putState(
                "m.room.power_levels", stateKey: "",
                content: [
                    "users": users, "users_default": 0, "events": ["m.room.name": 50, "m.room.power_levels": 100], "events_default": 0,
                    "state_default": 50, "ban": 50, "kick": 50, "redact": 50, "invite": 0, "notifications": ["room": 50], "extra": 1,
                ], in: room))
        return subjects
    }
}
