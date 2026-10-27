import FabricAPI
import FabricAppRole
import FabricCore
import FabricJSON
import FabricNet
import FabricNotify
import FabricStore
import FabricTestScratchTesting
import FabricUI
import Testing

/// The per-room notification backend composed into the production window (`AccountSurface.notifications`; PN 1.12,
/// DESIGN 3.4 and 3.13, `push.md` room and override rules): for a room that has no push rule of its own, applying a
/// setting through the shown account's surface records the shared-document edit that the owner sends as the spec's
/// per-rule `PUT`, and the surface's read of the room, followed on the account's feed, shows the new state once the
/// server's rules come back through sync. Weaker oracle: the homeserver's answers are scripted as a spec-following server
/// sends them, each switching to the state after the write once the write's `PUT` starts.
@MainActor
@Suite(.serialized, .scratchDirectory, .timeLimit(.minutes(2)))
struct RoomNotificationsCompositionTests {
    /// The room, seeded without any push rule of its own.
    static let room = try! RoomId("!room0:fabric.test")
    /// The path of every `/sync` request.
    static let syncPath = "/_matrix/client/v3/sync"
    /// The path of the ruleset the shared-document edit reads before and after its write.
    static let rulesPath = "/_matrix/client/v3/pushrules/global/"
    /// The room's override rule.
    static let overridePath = "/_matrix/client/v3/pushrules/global/override/!room0:fabric.test"
    /// The room's room rule.
    static let roomRulePath = "/_matrix/client/v3/pushrules/global/room/!room0:fabric.test"

    /// The room has no rule: Hide Alerts while "Notify me when my name is mentioned" is off applies mute, which sends
    /// exactly one `PUT` of the room's override rule with no actions and an `event_match` condition on `room_id`, and
    /// no room rule; once the echo arrives the surface's read says the alerts are hidden.
    @Test func hidingAlertsOfARoomWithoutARuleWritesAnOverrideRule() async throws {
        // Arrange
        let mute = Self.muteRule
        let open = try await OpenWindow.launch(rooms: 1) { scene, _ in
            Self.script(scene.transport, before: Self.ruleset(), after: Self.ruleset(override: [mute]), put: Self.overridePath)
        }
        await open.waitUntilOwned()
        let before = try await open.session.surface.notifications.state(of: Self.room)

        // Act
        let outcome = await open.session.surface.notifications.apply(.mute, to: Self.room)
        let after = try await Self.state(in: open) { $0.alertsHidden }
        let puts = open.scene.transport.requests(.put, Self.overridePath)
        let roomRules = open.scene.transport.count(.put, Self.roomRulePath)
        await open.close()

        // Assert
        #expect(before.setting == .defaultSetting)
        #expect(!before.alertsHidden)
        #expect(outcome == .applied)
        #expect(puts.count == 1)
        let body = try JSONDocument.parse(try #require(puts.first).body).root
        #expect(try body.decode(JSONValue.self, at: "actions") == [])
        let conditions = try body.member("conditions").elements()
        #expect(conditions.count == 1)
        #expect(try conditions.first?.decode(String.self, at: "kind") == "event_match")
        #expect(try conditions.first?.decode(String.self, at: "key") == "room_id")
        #expect(try conditions.first?.decode(String.self, at: "pattern") == Self.room.rawValue)
        #expect(roomRules == 0)
        #expect(after.setting == .mute)
    }

    /// The room has no rule: mentions and keywords only (Hide Alerts while "Notify me when my name is mentioned" is on)
    /// sends one `PUT` of the room rule with no actions and no override; once the echo arrives the read says mentions
    /// and keywords with the alerts hidden.
    @Test func mentionsOnlyForARoomWithoutARuleWritesARoomRule() async throws {
        // Arrange
        let quiet = Self.roomRule(actions: "[]")
        let open = try await OpenWindow.launch(rooms: 1) { scene, _ in
            Self.script(scene.transport, before: Self.ruleset(), after: Self.ruleset(room: [quiet]), put: Self.roomRulePath)
        }
        await open.waitUntilOwned()

        // Act
        let outcome = await open.session.surface.notifications.apply(.mentionsAndKeywords, to: Self.room)
        let after = try await Self.state(in: open) { $0.setting == .mentionsAndKeywords }
        let puts = open.scene.transport.requests(.put, Self.roomRulePath)
        let overrides = open.scene.transport.count(.put, Self.overridePath)
        await open.close()

        // Assert
        #expect(outcome == .applied)
        #expect(puts.count == 1)
        let body = try JSONDocument.parse(try #require(puts.first).body).root
        #expect(try body.decode(JSONValue.self, at: "actions") == [])
        #expect(try body.decodeIfPresent(JSONValue.self, at: "conditions") == nil)
        #expect(overrides == 0)
        #expect(after.alertsHidden)
    }

    /// In a group room (three members) whose default is mentions-only (`.m.rule.message` and `.m.rule.encrypted`
    /// disabled) and that has no rule, the read offers Notify for Every Message by its default level; applying all
    /// messages sends one `PUT` of the room rule with `notify` and the default sound, and once the echo arrives the read
    /// says every message with the alerts shown.
    @Test func everyMessageInAMentionsOnlyRoomWritesANotifyingRoomRule() async throws {
        // Arrange
        let loud = Self.roomRule(actions: #"["notify",{"set_tweak":"sound","value":"default"}]"#)
        let quietDefaults = [Self.underride(".m.rule.message"), Self.underride(".m.rule.encrypted")]
        let open = try await OpenWindow.launch(rooms: 1, crowdedIn: [0]) { scene, _ in
            Self.script(
                scene.transport, before: Self.ruleset(underride: quietDefaults), after: Self.ruleset(room: [loud], underride: quietDefaults),
                put: Self.roomRulePath)
        }
        await open.waitUntilOwned()
        let before = try await Self.state(in: open) { $0.defaultLevel == .mentionsAndKeywordsOnly }

        // Act
        let outcome = await open.session.surface.notifications.apply(.allMessages, to: Self.room)
        let after = try await Self.state(in: open) { $0.setting == .allMessages }
        let puts = open.scene.transport.requests(.put, Self.roomRulePath)
        await open.close()

        // Assert
        #expect(before.setting == .defaultSetting)
        #expect(outcome == .applied)
        #expect(puts.count == 1)
        let body = try JSONDocument.parse(try #require(puts.first).body).root
        let actions = try body.member("actions").elements()
        #expect(try actions.first?.decode(String.self) == "notify")
        #expect(try actions.last?.decode(String.self, at: "set_tweak") == "sound")
        #expect(!after.alertsHidden)
        #expect(after.defaultLevel == .mentionsAndKeywordsOnly)
    }

    /// Scripts the server before and after the write `PUT put`: `/sync` and the ruleset answer `before` until the
    /// write's request starts, then `after`, and the write itself succeeds.
    static func script(_ transport: CountingTransport, before: String, after: String, put: String) {
        transport.answer(.get, syncPath, status: 200, body: sync("s1", global: before))
        transport.answer(.get, rulesPath, status: 200, body: before)
        transport.answer(.put, put, status: 200, body: "{}")
        transport.answer(.get, rulesPath, status: 200, body: after, onceStarted: .put, put)
        transport.answer(.get, syncPath, status: 200, body: sync("s2", global: after), onceStarted: .put, put)
    }

    /// Reads the room's state through the surface, and again at every commit the read says concerns the room (its
    /// `roomInterest` on the account's feed), until `done` holds; the suite's time limit ends a wait for a state that
    /// never comes.
    static func state(in open: OpenWindow, until done: (RoomNotificationState) -> Bool) async throws -> RoomNotificationState {
        let surface = open.session.surface
        let subscription = surface.feed.subscribe(NotificationRulesReading.roomInterest)
        var state = try await surface.notifications.state(of: room)
        var wakeups = subscription.wakeups.makeAsyncIterator()
        while !done(state), await wakeups.next() != nil {
            if subscription.drain().contains(where: { NotificationRulesReading.touches($0.changes, room: room) }) {
                state = try await surface.notifications.state(of: room)
            }
        }
        return state
    }

    /// A `/sync` answer with next batch `next` whose global account data holds `m.push_rules` with the ruleset `global`.
    static func sync(_ next: String, global: String) -> String {
        #"{"next_batch":"\#(next)","account_data":{"events":[{"type":"m.push_rules","content":{"global":\#(global)}}]}}"#
    }

    /// A global ruleset of the given rules per kind (JSON texts).
    static func ruleset(override: [String] = [], room: [String] = [], underride: [String] = []) -> String {
        #"{"override":[\#(override.joined(separator: ","))],"content":[],"room":[\#(room.joined(separator: ","))],"sender":[],"underride":[\#(underride.joined(separator: ","))]}"#
    }

    /// The room's mute override as the server holds it after the write.
    static let muteRule =
        #"{"rule_id":"!room0:fabric.test","default":false,"enabled":true,"conditions":[{"kind":"event_match","key":"room_id","pattern":"!room0:fabric.test"}],"actions":[]}"#

    /// The room's room rule with `actions` (a JSON array text).
    static func roomRule(actions: String) -> String {
        #"{"rule_id":"!room0:fabric.test","default":false,"enabled":true,"actions":\#(actions)}"#
    }

    /// The disabled predefined underride `id`.
    static func underride(_ id: String) -> String {
        #"{"rule_id":"\#(id)","default":true,"enabled":false,"conditions":[],"actions":["notify"]}"#
    }
}
