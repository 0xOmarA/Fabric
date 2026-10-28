import FabricCore
import FabricJSON
import FabricNotify
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Testing

/// `NotificationRulesReading` over a store (PN 1.12; DESIGN 3.4, 3.13): any room's notification state from the stored
/// rules and room facts, a room with no rule of its own included, with the level the default underrides give it, read
/// the way the ledger reads the same facts; and the keyword list the notification pane shows.
@Suite(.scratchDirectory)
struct NotificationRulesReadingTests {
    /// Alice.
    static let alice = try! UserId("@alice:example.org")
    /// Bob.
    static let bob = try! UserId("@bob:example.org")
    /// A group room: the user, Alice and Bob.
    static let group = try! RoomId("!group:example.org")

    /// A predefined underride of `id` with its spec conditions left out (the reading looks at its ID, state and
    /// actions), enabled or not, with `actions` (`notify` unless given).
    static func underride(_ id: String, enabled: Bool, actions: JSONValue = ["notify"]) -> JSONValue {
        ["rule_id": .string(id), "default": true, "enabled": .bool(enabled), "conditions": [], "actions": actions]
    }

    /// The mute override of `room` as Fabric and other clients write it.
    static func mute(_ room: RoomId) -> JSONValue {
        [
            "rule_id": .string(room.rawValue), "default": false, "enabled": true,
            "conditions": [["kind": "event_match", "key": "room_id", "pattern": .string(room.rawValue)]], "actions": [],
        ]
    }

    /// Writes `global` as the user's `m.push_rules`.
    static func store(_ global: JSONValue, in fixture: LedgerFixture) async throws {
        try await fixture.write(.commandImport(.random())) { txn throws(StoreFailure) in
            try txn.execute(TestRulesWrite.global, (["global": global] as JSONValue).encoded(), effect: .changes([.pushRules: [.account]]))
        }
    }

    /// Marks `room` encrypted, as a valid `m.room.encryption` does.
    static func encrypt(_ room: RoomId, in fixture: LedgerFixture) async throws {
        let settings = EncryptionSettings(algorithm: .megolmV1, rotation: .specDefaults, event: try EventNid(1))
        try await fixture.write(.commandImport(.random())) { txn throws(StoreFailure) in
            try RoomEncryptionStore.observe(.validEvent(settings), evidence: .streamStateEvent, room: room, nid: try txn.intern(room), in: &txn)
        }
    }

    /// The state of `room` as the window reads it.
    static func state(of room: RoomId, in fixture: LedgerFixture) async throws -> RoomNotificationState {
        try await fixture.read { snapshot throws(StoreFailure) in try NotificationRulesReading.room(room, of: LedgerFixture.me, in: snapshot) }
    }

    /// No `m.push_rules` stored and no rule of the room's own: the room follows the account's defaults, its alerts are
    /// not hidden, and the spec's `.m.rule.message` notifies for every message.
    @Test func roomStateOfARoomWithoutRulesIsDefaultWithItsDefaultLevel() async throws {
        // Arrange
        let fixture = try await LedgerFixture.make()
        try await fixture.createRoom(Self.group, members: [Self.alice, Self.bob])

        // Act
        let state = try await Self.state(of: Self.group, in: fixture)
        await fixture.release()

        // Assert
        #expect(state == RoomNotificationState(room: Self.group, setting: .defaultSetting, defaultLevel: .everyMessage))
        #expect(!state.alertsHidden)
    }

    /// The room's mute override reads as mute with alerts hidden; another room's override changes nothing for it.
    @Test func roomStateReadsMuteFromTheOverrideRule() async throws {
        // Arrange
        let other = try RoomId("!other:example.org")
        let fixture = try await LedgerFixture.make()
        try await fixture.createRoom(Self.group, members: [Self.alice, Self.bob])
        try await fixture.createRoom(other, members: [Self.alice, Self.bob])
        try await Self.store(["override": [Self.mute(Self.group)]], in: fixture)

        // Act
        let muted = try await Self.state(of: Self.group, in: fixture)
        let untouched = try await Self.state(of: other, in: fixture)
        await fixture.release()

        // Assert
        #expect(muted.setting == .mute)
        #expect(muted.alertsHidden)
        #expect(untouched.setting == .defaultSetting)
        #expect(!untouched.alertsHidden)
    }

    /// A room rule without `notify` (what Hide Alerts writes while "Notify me when my name is mentioned" is on) reads as
    /// mentions and keywords with alerts hidden; a room rule with `notify` (Notify for Every Message) reads as all
    /// messages with alerts shown (DESIGN 3.13).
    @Test func roomStateReadsMentionsOnlyFromARoomRuleWithoutNotify() async throws {
        // Arrange
        let loud = try RoomId("!loud:example.org")
        let fixture = try await LedgerFixture.make()
        try await fixture.createRoom(Self.group, members: [Self.alice, Self.bob])
        try await fixture.createRoom(loud, members: [Self.alice, Self.bob])
        let quiet: JSONValue = ["rule_id": .string(Self.group.rawValue), "default": false, "enabled": true, "actions": []]
        let every: JSONValue = ["rule_id": .string(loud.rawValue), "default": false, "enabled": true, "actions": ["notify"]]
        try await Self.store(["room": [quiet, every]], in: fixture)

        // Act
        let hidden = try await Self.state(of: Self.group, in: fixture)
        let notifying = try await Self.state(of: loud, in: fixture)
        await fixture.release()

        // Assert
        #expect(hidden.setting == .mentionsAndKeywords)
        #expect(hidden.alertsHidden)
        #expect(notifying.setting == .allMessages)
        #expect(!notifying.alertsHidden)
    }

    /// The default level comes from the default underride a room's messages reach: with the encrypted
    /// one-to-one and the encrypted group rules disabled and the clear ones enabled, a two-member encrypted room and an
    /// encrypted group read mentions-only while a two-member clear room and a clear group read every message; once
    /// `.m.rule.message` is disabled, the clear group reads mentions-only too.
    @Test func defaultLevelFollowsOneToOneAndEncryptedUnderrides() async throws {
        // Arrange
        let directEncrypted = try RoomId("!direct-encrypted:example.org")
        let directClear = try RoomId("!direct-clear:example.org")
        let groupEncrypted = try RoomId("!group-encrypted:example.org")
        let fixture = try await LedgerFixture.make()
        try await fixture.createRoom(directEncrypted, members: [Self.alice])
        try await fixture.createRoom(directClear, members: [Self.alice])
        try await fixture.createRoom(Self.group, members: [Self.alice, Self.bob])
        try await fixture.createRoom(groupEncrypted, members: [Self.alice, Self.bob])
        try await Self.encrypt(directEncrypted, in: fixture)
        try await Self.encrypt(groupEncrypted, in: fixture)
        let underrides: [JSONValue] = [
            Self.underride(".m.rule.encrypted_room_one_to_one", enabled: false), Self.underride(".m.rule.room_one_to_one", enabled: true),
            Self.underride(".m.rule.message", enabled: true), Self.underride(".m.rule.encrypted", enabled: false),
        ]
        try await Self.store(["underride": .array(underrides)], in: fixture)

        // Act
        let levels = [
            try await Self.state(of: directEncrypted, in: fixture).defaultLevel, try await Self.state(of: directClear, in: fixture).defaultLevel,
            try await Self.state(of: Self.group, in: fixture).defaultLevel, try await Self.state(of: groupEncrypted, in: fixture).defaultLevel,
        ]
        try await Self.store(["underride": [Self.underride(".m.rule.message", enabled: false)]], in: fixture)
        let groupAfter = try await Self.state(of: Self.group, in: fixture).defaultLevel
        await fixture.release()

        // Assert
        #expect(levels == [.mentionsAndKeywordsOnly, .everyMessage, .everyMessage, .mentionsAndKeywordsOnly])
        #expect(groupAfter == .mentionsAndKeywordsOnly)
    }

    /// With the one-to-one underrides disabled (Fabric's own Direct chats off) and `.m.rule.message` and
    /// `.m.rule.encrypted` enabled, push evaluation falls through the disabled rules (spec: disabled rules never match),
    /// so a two-member clear room's messages notify through `.m.rule.message` and a two-member encrypted room's through
    /// `.m.rule.encrypted`: both read every message, and Notify for Every Message is not offered there.
    @Test func disabledOneToOneRulesFallThroughToTheMessageAndEncryptedRules() async throws {
        // Arrange
        let directEncrypted = try RoomId("!direct-encrypted:example.org")
        let directClear = try RoomId("!direct-clear:example.org")
        let fixture = try await LedgerFixture.make()
        try await fixture.createRoom(directEncrypted, members: [Self.alice])
        try await fixture.createRoom(directClear, members: [Self.alice])
        try await Self.encrypt(directEncrypted, in: fixture)
        let underrides: [JSONValue] = [
            Self.underride(".m.rule.encrypted_room_one_to_one", enabled: false), Self.underride(".m.rule.room_one_to_one", enabled: false),
            Self.underride(".m.rule.message", enabled: true), Self.underride(".m.rule.encrypted", enabled: true),
        ]
        try await Self.store(["underride": .array(underrides)], in: fixture)

        // Act
        let encrypted = try await Self.state(of: directEncrypted, in: fixture).defaultLevel
        let clear = try await Self.state(of: directClear, in: fixture).defaultLevel
        await fixture.release()

        // Assert
        #expect(encrypted == .everyMessage)
        #expect(clear == .everyMessage)
    }

    /// The first enabled default underride that matches decides, as in push evaluation: an enabled
    /// `.m.rule.room_one_to_one` without `notify` stops a two-member clear room at mentions and keywords only although
    /// `.m.rule.message` after it notifies, while a group room, which the one-to-one rule does not match, reaches
    /// `.m.rule.message` and reads every message.
    @Test func firstMatchingDefaultUnderrideDecidesEvenWithoutNotify() async throws {
        // Arrange
        let directClear = try RoomId("!direct-clear:example.org")
        let fixture = try await LedgerFixture.make()
        try await fixture.createRoom(directClear, members: [Self.alice])
        try await fixture.createRoom(Self.group, members: [Self.alice, Self.bob])
        let underrides: [JSONValue] = [
            Self.underride(".m.rule.room_one_to_one", enabled: true, actions: []), Self.underride(".m.rule.message", enabled: true),
        ]
        try await Self.store(["underride": .array(underrides)], in: fixture)

        // Act
        let direct = try await Self.state(of: directClear, in: fixture).defaultLevel
        let group = try await Self.state(of: Self.group, in: fixture).defaultLevel
        await fixture.release()

        // Assert
        #expect(direct == .mentionsAndKeywordsOnly)
        #expect(group == .everyMessage)
    }

    /// A commit concerns a room's state when it marks push rules (account-wide), or membership or room state inside that
    /// room, or arrives as another process's coarse record; membership of another room, or the room's timeline, does
    /// not.
    @Test func roomInterestCoversRulesMembersAndEncryptionOfTheRoomOnly() throws {
        // Arrange
        let other = try RoomId("!other:example.org")
        let concerning: [DirtySet] = [
            DirtySet([.pushRules: [.account]]), DirtySet([.membership: [.room(Self.group)]]), DirtySet([.roomState: [.room(Self.group)]]),
            DirtySet.everything,
        ]
        let unrelated: [DirtySet] = [DirtySet([.membership: [.room(other)]]), DirtySet([.timeline: [.room(Self.group)]])]

        // Act
        let touched = concerning.map { NotificationRulesReading.touches($0, room: Self.group) }
        let untouched = unrelated.map { NotificationRulesReading.touches($0, room: Self.group) }

        // Assert
        #expect(touched == [true, true, true, true])
        #expect(untouched == [false, false])
    }

    /// The keyword list shows the patterns of the account's content rules that are enabled and notify, once each and in
    /// rule order: a disabled rule, a `dont_notify` rule and a server-default rule are left out, a rule whose ID differs
    /// from its pattern (another client's base64 ID) shows its pattern, and a second rule of the same pattern in
    /// another case is not listed again.
    @Test func keywordListShowsPatternsOfEnabledNotifyingRulesOnly() async throws {
        // Arrange
        let fixture = try await LedgerFixture.make()
        let notify: JSONValue = ["notify", ["set_tweak": "highlight"]]
        let content: [JSONValue] = [
            ["rule_id": "Y2FrZQ", "default": false, "enabled": true, "pattern": "cake", "actions": notify],
            ["rule_id": "pie", "default": false, "enabled": false, "pattern": "pie", "actions": notify],
            ["rule_id": "tea", "default": false, "enabled": true, "pattern": "tea", "actions": ["dont_notify"]],
            ["rule_id": "CAKE", "default": false, "enabled": true, "pattern": "CAKE", "actions": notify],
            ["rule_id": ".m.rule.contains_user_name", "default": true, "enabled": true, "pattern": "me", "actions": notify],
            ["rule_id": "Yy9jKys", "default": false, "enabled": true, "pattern": "c/c++", "actions": notify],
        ]
        try await Self.store(["content": .array(content)], in: fixture)

        // Act
        let summary = try await fixture.read { snapshot throws(StoreFailure) in try NotificationRulesReading.summary(of: LedgerFixture.me, in: snapshot) }
        await fixture.release()

        // Assert
        #expect(summary.keywords == ["cake", "c/c++"])
    }
}
