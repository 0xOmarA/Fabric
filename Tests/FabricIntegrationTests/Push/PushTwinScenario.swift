import FabricCore
import FabricJSON
import FabricProtocol
import FabricPush
import FabricTestHarness
import Foundation

/// The tuwunel side of the evaluator differential test (PN 4.1): unencrypted rooms with the same members,
/// power levels and rules tuwunel evaluates, events that exercise every spec condition kind and every
/// default rule, and the decisions tuwunel recorded for the observing user (`GET /notifications`).
///
/// Everything is driven with raw client-server requests under the users' tokens, never through Fabric, so
/// the oracle shares no code with the evaluator. The observer is `alice`; `bob` creates every room (a
/// creator, power 100, and in the version 12 room a creator above every integer); `carol` has power 0 and
/// `dave` is muted by a sender rule.
struct PushTwinScenario {
    /// The server.
    let instance: TuwunelInstance
    /// The observing user, whose rules and notifications are compared.
    let alice: TestAccount
    /// The rooms' creator.
    let bob: TestAccount
    /// A member at power 0.
    let carol: TestAccount
    /// A member muted by a sender rule.
    let dave: TestAccount

    /// Registers the users (an admin first, so the observer is not in the admin room) and sets the
    /// observer's display name, which tuwunel reads for `contains_display_name`.
    static func start(instance: TuwunelInstance) async throws -> PushTwinScenario {
        _ = try await instance.admin()
        let scenario = PushTwinScenario(
            instance: instance, alice: try await instance.registerUser(prefix: "alice"), bob: try await instance.registerUser(prefix: "bob"),
            carol: try await instance.registerUser(prefix: "carol"), dave: try await instance.registerUser(prefix: "dave"))
        _ = try await scenario.call(
            .put, "/_matrix/client/v3/profile/\(segment(scenario.alice.userID.rawValue))/displayname", body: ["displayname": "Alicia"],
            as: scenario.alice)
        return scenario
    }

    /// Creates a room as `bob`, invites `members` and lets each join; `version` and `powerLevels` override
    /// the server's defaults when given.
    func room(members: [TestAccount], version: String? = nil, powerLevels: JSONValue? = nil) async throws -> RoomId {
        var body = JSONObject(members: [JSONObject.Member(key: "preset", value: "private_chat")])
        body["invite"] = .array(members.map { .string($0.userID.rawValue) })
        body["room_version"] = version.map(JSONValue.string)
        body["power_level_content_override"] = powerLevels
        let room = try await call(.post, "/_matrix/client/v3/createRoom", body: .object(body), as: bob).root.decode(RoomId.self, at: "room_id")
        for member in members {
            _ = try await call(.post, "/_matrix/client/v3/rooms/\(Self.segment(room.rawValue))/join", body: [:], as: member)
        }
        return room
    }

    /// Creates a room as `bob` and invites `alice` without her joining.
    func invitation() async throws -> RoomId {
        try await call(.post, "/_matrix/client/v3/createRoom", body: ["preset": "private_chat", "invite": [.string(alice.userID.rawValue)]], as: bob)
            .root.decode(RoomId.self, at: "room_id")
    }

    /// Sends a message event and returns its ID.
    func send(_ type: String, _ content: JSONValue, in room: RoomId, as sender: TestAccount) async throws -> EventId {
        let path = "/_matrix/client/v3/rooms/\(Self.segment(room.rawValue))/send/\(Self.segment(type))/\(UUID().uuidString)"
        return try await call(.put, path, body: content, as: sender).root.decode(EventId.self, at: "event_id")
    }

    /// Sends a state event and returns its ID.
    func state(_ type: String, key: String = "", _ content: JSONValue, in room: RoomId, as sender: TestAccount) async throws -> EventId {
        let path = "/_matrix/client/v3/rooms/\(Self.segment(room.rawValue))/state/\(Self.segment(type))/\(Self.segment(key))"
        return try await call(.put, path, body: content, as: sender).root.decode(EventId.self, at: "event_id")
    }

    /// Creates or replaces one of the observer's rules.
    func putRule(_ kind: String, _ ruleId: String, _ body: JSONValue) async throws {
        _ = try await call(.put, "/_matrix/client/v3/pushrules/global/\(kind)/\(Self.segment(ruleId))", body: body, as: alice)
    }

    /// Disables one of the observer's rules.
    func disableRule(_ kind: String, _ ruleId: String) async throws {
        _ = try await call(.put, "/_matrix/client/v3/pushrules/global/\(kind)/\(Self.segment(ruleId))/enabled", body: ["enabled": false], as: alice)
    }

    /// The observer's rules as tuwunel evaluates them (`GET /pushrules/`), decoded by Fabric.
    func rules() async throws -> PushRuleset {
        let global = try await call(.get, "/_matrix/client/v3/pushrules/", as: alice).root.decode(PushRulesetDefinition.self, at: "global")
        return PushRuleset(global, ownUserId: alice.userID)
    }

    /// The actions tuwunel recorded per notified event of the observer, every page of `GET /notifications`.
    func notifications() async throws -> [EventId: [PushAction]] {
        var found: [EventId: [PushAction]] = [:]
        var from: String?
        repeat {
            let query = ["limit": "100"].merging(from.map { ["from": $0] } ?? [:]) { first, _ in first }
            let page = try await call(.get, "/_matrix/client/v3/notifications", query: query, as: alice).root
            for notification in try page.member("notifications").elements() {
                let event = try notification.member("event").decode(EventId.self, at: "event_id")
                found[event] = try notification.member("actions").elements().map { try PushAction(json: $0) }
            }
            from = try page.decodeIfPresent(String.self, at: "next_token")
        } while from != nil
        return found
    }

    /// The ID of the current state event of `type` and `key` in `room`, read as `bob`.
    func stateEventId(_ type: String, key: String, in room: RoomId) async throws -> EventId {
        let events = try await call(.get, "/_matrix/client/v3/rooms/\(Self.segment(room.rawValue))/state", as: bob).root.elements()
        let match = events.first { (try? $0.decode(String.self, at: "type")) == type && (try? $0.decode(String.self, at: "state_key")) == key }
        guard let match else {
            throw HarnessFailure.malformed(what: "room state", reason: "no \(type) with state key \(key)")
        }
        return try match.decode(EventId.self, at: "event_id")
    }

    /// The event as tuwunel serves it to `bob`, a member of every room.
    func served(_ event: EventId, in room: RoomId) async throws -> JSONDocument {
        try await call(.get, "/_matrix/client/v3/rooms/\(Self.segment(room.rawValue))/event/\(Self.segment(event.rawValue))", as: bob)
    }

    /// The context tuwunel had for an event of `sender` in `room`: the observer's global display name,
    /// the joined member count, and the sender's power and the notification levels under the room's
    /// version rules, all read back from tuwunel.
    func context(room: RoomId, sender: UserId) async throws -> PushEvaluationContext {
        let encoded = Self.segment(room.rawValue)
        let state = try await call(.get, "/_matrix/client/v3/rooms/\(encoded)/state", as: bob).root.elements()
        func content(_ type: String) throws -> (sender: UserId, content: JSONView)? {
            try state.first { (try? $0.decode(String.self, at: "type")) == type }.map { event in
                (sender: try event.decode(UserId.self, at: "sender"), content: try event.member("content"))
            }
        }
        guard let create = try content("m.room.create"),
            let version = KnownRoomVersion(rawValue: (try create.content.decodeIfPresent(String.self, at: "room_version")) ?? "1")
        else {
            throw HarnessFailure.malformed(what: "room state", reason: "no create event of a known version")
        }
        let rules = version.rules
        let creators = try rules.creators(createSender: create.sender, content: create.content)
        let levels = try content("m.room.power_levels").map { try rules.powerLevels(from: $0.content, creators: creators) } ?? rules.powerLevelsWithoutEvent()
        let joined = try await call(.get, "/_matrix/client/v3/rooms/\(encoded)/joined_members", as: bob).root.member("joined").count
        return PushEvaluationContext(
            ownUserId: alice.userID, ownDisplayName: .known(UserText("Alicia")), joinedMemberCount: .known(joined),
            senderPower: .known(levels.effectivePower(of: sender, creators: creators)), notificationPowers: .known(NotificationPowers(levels)))
    }

    /// One raw request as `account`, answered with a 2xx JSON document.
    @discardableResult
    func call(
        _ method: HTTPMethod, _ path: String, query: [String: String] = [:], body: JSONValue? = nil, as account: TestAccount
    ) async throws -> JSONDocument {
        try await instance.request(RawAdminRequest(method: method, path: path, query: query, body: body), as: account)
            .requiring(status: 200..<300, path: path).document()
    }

    /// One percent-encoded path segment.
    static func segment(_ text: String) -> String {
        let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return text.addingPercentEncoding(withAllowedCharacters: unreserved) ?? text
    }
}

/// One event of the scenario.
struct TwinSubject: Sendable {
    /// What the event exercises.
    let label: String
    /// Its room.
    let room: RoomId
    /// The event.
    let event: EventId
    /// Its sender.
    let sender: UserId
}

/// The effect of a decision that tuwunel's notification list can show: notify or not, highlight and sound.
struct TwinEffect: Sendable, Equatable, CustomStringConvertible {
    /// Whether the event notifies.
    let notifies: Bool
    /// Whether it highlights (only meaningful when it notifies).
    let highlights: Bool
    /// The sound tweak's name, if any.
    let sound: String?

    /// The silent effect.
    static let silent = TwinEffect(notifies: false, highlights: false, sound: nil)

    /// The effect of Fabric's decision; an undetermined decision is not an effect tuwunel can show.
    init?(_ decision: PushDecision) {
        switch decision {
        case .notify(let presentation):
            self.init(notifies: true, highlights: presentation.highlight == .highlight, sound: Self.name(of: presentation.sound))
        case .silent:
            self = .silent
        case .undetermined:
            return nil
        }
    }

    /// The effect of the actions tuwunel recorded; an event it did not list is silent.
    init(_ actions: [PushAction]?) {
        let effect = actions.map(PushActions.init)
        switch effect?.notify {
        case .notify?:
            self.init(notifies: true, highlights: effect?.highlight == .highlight, sound: effect.flatMap { Self.name(of: $0.sound) })
        case .silent?, nil:
            self = .silent
        }
    }

    /// An effect of the given parts.
    init(notifies: Bool, highlights: Bool, sound: String?) {
        self.notifies = notifies
        self.highlights = highlights
        self.sound = sound
    }

    /// The tweak's sound name.
    private static func name(of sound: SoundTweak) -> String? {
        switch sound {
        case .none: nil
        case .standard: "default"
        case .ring: "ring"
        case .named(let name): name
        }
    }

    /// `notify/highlight/sound` or `silent`.
    var description: String {
        notifies ? "notify highlight=\(highlights) sound=\(sound ?? "-")" : "silent"
    }
}
