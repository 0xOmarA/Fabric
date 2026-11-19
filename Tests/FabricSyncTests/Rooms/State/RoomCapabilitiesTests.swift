import FabricCore
import FabricJSON
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Testing

/// DC 9.7's `RoomCapabilities`, the mirror of the authorization rules (`rooms/v12.md` rules 4 to 10, `redaction.yaml`,
/// `m.room.power_levels`), checked over room versions 9, 10 and 12 for the pure function and over stored state for the
/// read `RoomFacts.capabilities(of:in:)`.
@Suite(.scratchDirectory)
struct RoomCapabilitiesTests {
    /// Kick and ban need the level and a target strictly below the sender: a target one below is removable, an equal
    /// one is not (`<` not `<=`), and a sender exactly at the level qualifies (`>=` not `>`), one below does not.
    @Test(arguments: [KnownRoomVersion.v9, .v10, .v12])
    func kickAndBanNeedTheLevelAndATargetStrictlyBelow(_ version: KnownRoomVersion) throws {
        // Arrange
        let levels = #"{"kick":50,"ban":50,"users":{"@me:example.org":50,"@bob:example.org":49,"@carol:example.org":50,"@dan:example.org":49}}"#
        let me = try PowerRoom(version: version, levels: levels).capabilities()
        let dan = try PowerRoom(version: version, levels: levels).capabilities(of: PowerRoom.dan)

        // Act
        let answers = [me.kick(PowerRoom.bob), me.ban(PowerRoom.bob), me.kick(PowerRoom.carol), me.ban(PowerRoom.carol), dan.kick(PowerRoom.bob)]

        // Assert
        #expect(answers[0] == .allowed)
        #expect(answers[1] == .allowed)
        #expect(answers[2] == .denied(.targetNotOutranked(.level(50))))
        #expect(answers[3] == .denied(.targetNotOutranked(.level(50))))
        #expect(answers[4] == .denied(.belowLevel(RequiredLevel(source: .kick, level: 50))))
    }

    /// An invite is refused for someone joined or banned whatever the sender's power (rule 4.3), allowed for someone
    /// who left or was never a member, unknown while the member list cannot tell, and needs the invite level.
    @Test(arguments: [KnownRoomVersion.v9, .v10, .v12])
    func inviteIsDeniedForJoinedOrBannedTargetsEvenForAnAdmin(_ version: KnownRoomVersion) throws {
        // Arrange
        let admin = try PowerRoom(version: version, levels: #"{"invite":50,"users":{"@me:example.org":100}}"#).capabilities()
        let member = try PowerRoom(version: version, levels: #"{"invite":50}"#).capabilities()

        // Act
        let answers = [
            admin.invite(.current(.join)), admin.invite(.current(.ban)), admin.invite(.current(.leave)), admin.invite(.notAMember),
            admin.invite(.unknown(.partialData)), member.invite(.notAMember),
        ]

        // Assert
        #expect(answers[0] == .denied(.targetMembership(.join)))
        #expect(answers[1] == .denied(.targetMembership(.ban)))
        #expect(answers[2] == .allowed)
        #expect(answers[3] == .allowed)
        #expect(answers[4] == .unknown(.targetMembership(.partialData)))
        #expect(answers[5] == .denied(.belowLevel(RequiredLevel(source: .invite, level: 50))))
    }

    /// Unbanning needs both the ban and the kick level and a target below the sender: a sender at the ban level but
    /// under the kick level may ban and may not unban.
    @Test(arguments: [KnownRoomVersion.v9, .v10, .v12])
    func unbanNeedsBothTheKickAndTheBanLevel(_ version: KnownRoomVersion) throws {
        // Arrange
        let levels = #"{"ban":50,"kick":75,"users":{"@me:example.org":50,"@carol:example.org":75}}"#
        let me = try PowerRoom(version: version, levels: levels).capabilities()
        let carol = try PowerRoom(version: version, levels: levels).capabilities(of: PowerRoom.carol)

        // Act
        let answers = [me.ban(PowerRoom.bob), me.unban(PowerRoom.bob), carol.unban(PowerRoom.bob), carol.unban(PowerRoom.me)]

        // Assert
        #expect(answers[0] == .allowed)
        #expect(answers[1] == .denied(.belowLevel(RequiredLevel(source: .kick, level: 75))))
        #expect(answers[2] == .allowed)
        #expect(answers[3] == .allowed)
    }

    /// Own redactions follow the `m.room.redaction` event level (`events`, else `events_default`); another user's also
    /// need `redact` (50 when absent), and `users_default` is the power of an unlisted user.
    @Test(arguments: [KnownRoomVersion.v9, .v10, .v12])
    func redactionRightsFollowTheRedactionEventLevelAndTheRedactLevel(_ version: KnownRoomVersion) throws {
        // Arrange
        let rooms = try [
            PowerRoom(version: version, levels: #"{"users":{"@me:example.org":50}}"#),
            PowerRoom(version: version, levels: #"{}"#),
            PowerRoom(version: version, levels: #"{"redact":50,"events":{"m.room.redaction":100},"users":{"@me:example.org":50}}"#),
            PowerRoom(version: version, levels: #"{"redact":100,"events":{"m.room.redaction":0},"users":{"@me:example.org":50}}"#),
            PowerRoom(version: version, levels: #"{"users_default":50}"#),
            PowerRoom(version: version, levels: #"{"events_default":10}"#),
        ].map { try $0.capabilities() }

        // Act
        let own = rooms.map { $0.redact(.own) }
        let others = rooms.map { $0.redact(.others) }

        // Assert
        let redaction = LevelSource.send(wireType: "m.room.redaction")
        #expect(own == [.allowed, .allowed, .denied(.belowLevel(RequiredLevel(source: redaction, level: 100))), .allowed, .allowed,
            .denied(.belowLevel(RequiredLevel(source: redaction, level: 10)))])
        #expect(others == [.allowed, .denied(.belowLevel(RequiredLevel(source: .redact, level: 50))),
            .denied(.belowLevel(RequiredLevel(source: redaction, level: 100))), .denied(.belowLevel(RequiredLevel(source: .redact, level: 100))),
            .allowed, .denied(.belowLevel(RequiredLevel(source: redaction, level: 10)))])
    }

    /// A version 12 creator redacts anything whatever the levels say; a version 10 creator only by its level.
    @Test func aVersionTwelveCreatorMayRedactOwnAndOthersEvents() throws {
        // Arrange
        let levels = #"{"redact":100,"events":{"m.room.redaction":100},"users":{"@me:example.org":99}}"#
        let twelve = try PowerRoom(version: .v12, levels: levels).capabilities(of: PowerRoom.alice)
        let ten = try PowerRoom(version: .v10, levels: #"{"redact":100,"events":{"m.room.redaction":100},"users":{"@alice:example.org":99}}"#)
            .capabilities(of: PowerRoom.alice)

        // Act
        let answers = [twelve.redact(.own), twelve.redact(.others), ten.redact(.own)]

        // Assert
        #expect(answers[0] == .allowed)
        #expect(answers[1] == .allowed)
        #expect(answers[2] == .denied(.belowLevel(RequiredLevel(source: .send(wireType: "m.room.redaction"), level: 100))))
    }

    /// Send levels: an `events` entry overrides `events_default` and `state_default`, a state event without one needs
    /// `state_default`, and a state key naming another user is refused while the sender's own is allowed (rule 9).
    @Test(arguments: [KnownRoomVersion.v9, .v10, .v12])
    func sendLevelsFollowEventsOverTheDefaults(_ version: KnownRoomVersion) throws {
        // Arrange
        let member = try PowerRoom(version: version, levels: #"{"events":{"m.room.message":20,"m.room.topic":0},"users":{"@me:example.org":10}}"#)
            .capabilities()
        let admin = try PowerRoom(version: version, levels: #"{"users":{"@me:example.org":100}}"#).capabilities()

        // Act
        let answers = [
            member.send(try EventType("m.room.message")), member.send(try EventType("m.reaction")), member.sendState(try EventType("m.room.topic"), stateKey: ""),
            member.sendState(try EventType("m.room.name"), stateKey: ""), admin.sendState(try EventType("org.example.pref"), stateKey: "@bob:example.org"),
            admin.sendState(try EventType("org.example.pref"), stateKey: "@me:example.org"),
        ]

        // Assert
        #expect(answers[0] == .denied(.belowLevel(RequiredLevel(source: .send(wireType: "m.room.message"), level: 20))))
        #expect(answers[1] == .allowed)
        #expect(answers[2] == .allowed)
        #expect(answers[3] == .denied(.belowLevel(RequiredLevel(source: .send(wireType: "m.room.name"), level: 50))))
        #expect(answers[4] == .denied(.otherUsersStateKey))
        #expect(answers[5] == .allowed)
    }

    /// A reaction reads `m.reaction`'s level in every room, encrypted, unencrypted or not yet known, never
    /// `m.room.encrypted`'s: Fabric sends it bare, as `m.reaction`, wherever it may send at all (DC 9.4's first named
    /// exception; the owner's report R19), so React is offered exactly where the server takes the reaction.
    @Test func aReactionReadsTheReactionLevelInEveryRoom() throws {
        // Arrange
        let reactionHigh = #"{"events":{"m.reaction":50,"m.room.encrypted":0}}"#
        let reactionLow = #"{"events":{"m.reaction":0,"m.room.encrypted":50}}"#
        let reaction = try EventType("m.reaction")
        let rooms: [CapabilityEncryption] = [.encrypted, .unencrypted, .unknown]

        // Act
        let high = try rooms.map { try PowerRoom(version: .v10, levels: reactionHigh, encryption: $0).capabilities().send(reaction) }
        let low = try rooms.map { try PowerRoom(version: .v10, levels: reactionLow, encryption: $0).capabilities().send(reaction) }

        // Assert
        #expect(high == Array(repeating: .denied(.belowLevel(RequiredLevel(source: .send(wireType: "m.reaction"), level: 50))), count: rooms.count))
        #expect(low == Array(repeating: .allowed, count: rooms.count))
    }

    /// A send reads the type on the wire: in an encrypted room `m.room.encrypted`'s level, whatever the plaintext type's;
    /// in an unencrypted room the type's own; while the encryption is unknown, the shared answer when both readings agree
    /// and unknown when they differ. A redaction keeps its own type in an encrypted room.
    @Test func sendsReadTheLevelOfTheTypeOnTheWire() throws {
        // Arrange
        let differing = #"{"events":{"m.room.message":0,"m.room.encrypted":50,"m.room.redaction":0}}"#
        let message = try EventType("m.room.message")
        let encrypted = try PowerRoom(version: .v10, levels: differing, encryption: .encrypted).capabilities()
        let plain = try PowerRoom(version: .v10, levels: differing, encryption: .unencrypted).capabilities()
        let unknown = try PowerRoom(version: .v10, levels: differing, encryption: .unknown).capabilities()
        let bothDeny = try PowerRoom(version: .v10, levels: #"{"events":{"m.room.message":50,"m.room.encrypted":20}}"#, encryption: .unknown).capabilities()
        let bothAllow = try PowerRoom(version: .v10, levels: #"{}"#, encryption: .unknown).capabilities()

        // Act
        let answers = [
            encrypted.send(message), plain.send(message), unknown.send(message), bothDeny.send(message), bothAllow.send(message),
            encrypted.redact(.own), encrypted.send(try EventType("m.room.redaction")),
        ]

        // Assert
        #expect(answers[0] == .denied(.belowLevel(RequiredLevel(source: .send(wireType: "m.room.encrypted"), level: 50))))
        #expect(answers[1] == .allowed)
        #expect(answers[2] == .unknown(.encryption))
        #expect(answers[3] == .denied(.belowLevel(RequiredLevel(source: .send(wireType: "m.room.encrypted"), level: 20))))
        #expect(answers[4] == .allowed)
        #expect(answers[5] == .allowed)
        #expect(answers[6] == .allowed)
    }

    /// Power-level changes (rules 10.6 to 10.10): raising a user above one's own level, editing a peer at one's level,
    /// changing a top-level level whose current value is above one's own and adding an `events` entry above it are
    /// refused; raising to exactly one's own level and lowering oneself are allowed.
    @Test(arguments: [KnownRoomVersion.v9, .v10, .v12])
    func powerLevelChangesFollowRuleTen(_ version: KnownRoomVersion) throws {
        // Arrange
        let current = #"{"ban":75,"users":{"@me:example.org":50,"@carol:example.org":50,"@bob:example.org":0}}"#
        let me = try PowerRoom(version: version, levels: current).capabilities()
        let proposals = [
            #"{"ban":75,"users":{"@me:example.org":50,"@carol:example.org":50,"@bob:example.org":51}}"#,
            #"{"ban":75,"users":{"@me:example.org":50,"@carol:example.org":50,"@bob:example.org":50}}"#,
            #"{"ban":75,"users":{"@me:example.org":50,"@carol:example.org":0,"@bob:example.org":0}}"#,
            #"{"ban":75,"users":{"@me:example.org":0,"@carol:example.org":50,"@bob:example.org":0}}"#,
            #"{"ban":50,"users":{"@me:example.org":50,"@carol:example.org":50,"@bob:example.org":0}}"#,
            #"{"ban":75,"events":{"m.room.name":75},"users":{"@me:example.org":50,"@carol:example.org":50,"@bob:example.org":0}}"#,
        ]

        // Act
        let answers = try proposals.map { me.powerLevelChange(to: try JSONDocument.parse(Array($0.utf8)).root) }

        // Assert
        #expect(answers[0] == .denied(.powerLevelChange(.userRaisedAboveOwn(PowerRoom.bob))))
        #expect(answers[1] == .allowed)
        #expect(answers[2] == .denied(.powerLevelChange(.userAtOrAboveOwn(PowerRoom.carol))))
        #expect(answers[3] == .allowed)
        #expect(answers[4] == .denied(.powerLevelChange(.levelAboveOwn(.ban))))
        #expect(answers[5] == .denied(.powerLevelChange(.eventLevelAboveOwn(try EventType("m.room.name")))))
    }

    /// Rule 10.6 compares presence, not only values: adding a top-level level the content did not state counts as an
    /// alteration even when the new value equals the default, so a sender below it may not add it.
    @Test func addingAnUnstatedLevelAboveOwnIsRefusedEvenAtItsDefault() throws {
        // Arrange
        let current = #"{"events":{"m.room.power_levels":40},"users":{"@me:example.org":40}}"#
        let me = try PowerRoom(version: .v10, levels: current).capabilities()
        let atDefault = #"{"kick":50,"events":{"m.room.power_levels":40},"users":{"@me:example.org":40}}"#
        let withinOwn = #"{"kick":40,"events":{"m.room.power_levels":40},"users":{"@me:example.org":40}}"#

        // Act
        let answers = try [atDefault, withinOwn].map { me.powerLevelChange(to: try JSONDocument.parse(Array($0.utf8)).root) }

        // Assert
        #expect(answers == [.denied(.powerLevelChange(.levelAboveOwn(.kick))), .allowed])
    }

    /// In version 12 a change that lists a creator in `users` is refused (rule 10.4), even by a creator.
    @Test func aVersionTwelveChangeListingACreatorIsRefused() throws {
        // Arrange
        let creator = try PowerRoom(version: .v12, levels: #"{"users":{"@me:example.org":100}}"#).capabilities(of: PowerRoom.alice)
        let listing = try JSONDocument.parse(Array(#"{"users":{"@me:example.org":100,"@alice:example.org":100}}"#.utf8)).root

        // Act
        let answer = creator.powerLevelChange(to: listing)

        // Assert
        #expect(answer == .denied(.powerLevelChange(.creatorListed(PowerRoom.alice))))
    }

    /// Version 12 creators (the create event's sender and `additional_creators`) outrank a 100-level admin, who can
    /// neither kick, ban nor give them a level; they read as Creator. In version 10 the same creator listed at 100 is an
    /// Admin whom nobody at or below 100 can remove.
    @Test func versionTwelveCreatorsOutrankEveryLevel() throws {
        // Arrange
        let twelve = try PowerRoom(version: .v12, levels: #"{"users":{"@me:example.org":100,"@bob:example.org":100}}"#, additional: [PowerRoom.carol])
        let ten = try PowerRoom(version: .v10, levels: #"{"users":{"@alice:example.org":100,"@me:example.org":100,"@bob:example.org":50}}"#)
        let admin = try twelve.capabilities()
        let creator = try twelve.capabilities(of: PowerRoom.alice)
        let tenAdmin = try ten.capabilities()
        let tenModerator = try ten.capabilities(of: PowerRoom.bob)

        // Act
        let removals = [admin.kick(PowerRoom.alice), admin.ban(PowerRoom.carol), creator.kick(PowerRoom.me), tenAdmin.kick(PowerRoom.alice), tenModerator.kick(PowerRoom.alice)]
        let roles = [admin.role(of: PowerRoom.alice), admin.role(of: PowerRoom.carol), admin.role(of: PowerRoom.me), tenAdmin.role(of: PowerRoom.alice)]
        let assignments = [
            admin.assignableLevels(for: PowerRoom.alice), admin.assignableLevels(for: PowerRoom.dan), admin.assignableLevels(for: PowerRoom.bob),
            admin.assignableLevels(for: PowerRoom.me), creator.assignableLevels(for: PowerRoom.me),
        ]

        // Assert
        #expect(removals[0] == .denied(.targetNotOutranked(.creator)))
        #expect(removals[1] == .denied(.targetNotOutranked(.creator)))
        #expect(removals[2] == .allowed)
        #expect(removals[3] == .denied(.targetNotOutranked(.level(100))))
        #expect(removals[4] == .denied(.targetNotOutranked(.level(100))))
        #expect(roles == [.known(.creator), .known(.creator), .known(.admin), .known(.admin)])
        #expect(assignments[0] == .denied(.powerLevelChange(.creatorListed(PowerRoom.alice))))
        #expect(assignments[1] == .upTo(.level(100)))
        #expect(assignments[2] == .denied(.powerLevelChange(.userAtOrAboveOwn(PowerRoom.bob))))
        #expect(assignments[3] == .upTo(.level(100)))
        #expect(assignments[4] == .upTo(.creator))
    }

    /// A room whose complete state has no power levels uses the defaults: the creator of a version 10 room has 100 and
    /// everyone else 0, with kick and ban at 50 and invite at 0.
    @Test func aRoomWithoutPowerLevelsReadsTheDefaults() async throws {
        // Arrange
        let harness = try await RoomStateHarness.make()
        try await harness.apply(try RoomEvents.join(RoomEvents.fullSnapshot(try PowerRoom.stored(version: "10", levels: nil))))
        let me = harness.facts
        let alice = RoomFacts(account: PowerRoom.alice)
        let room = RoomEvents.room

        // Act
        let mine = try await harness.read { txn throws(StoreFailure) in try me.capabilities(of: room, in: txn) }
        let creators = try await harness.read { txn throws(StoreFailure) in try alice.capabilities(of: room, in: txn) }

        // Assert
        #expect(mine.invite(.notAMember) == .allowed)
        #expect(mine.kick(PowerRoom.bob) == .denied(.belowLevel(RequiredLevel(source: .kick, level: 50))))
        #expect(mine.ban(PowerRoom.bob) == .denied(.belowLevel(RequiredLevel(source: .ban, level: 50))))
        #expect(mine.role(of: PowerRoom.alice) == .known(.admin))
        #expect(mine.role(of: PowerRoom.me) == .known(.member))
        #expect(creators.kick(PowerRoom.me) == .allowed)
    }

    /// While the power levels have not arrived (a joined room's new complete state still arriving in parts, so a
    /// missing key proves nothing) every answer is unknown, never denied.
    @Test func unknownPowerLevelsGiveUnknownNeverDenied() async throws {
        // Arrange
        let harness = try await RoomStateHarness.make()
        try await harness.apply(try RoomEvents.join(RoomEvents.fullSnapshot(try PowerRoom.stored(version: "10", levels: nil))))
        let firstPart = try [RoomEvents.state("m.room.create", "", #"{"room_version":"10"}"#, id: "$create")]
        try await harness.apply(
            RoomStatePart(room: RoomEvents.room, membership: .join, index: 0, events: .roomState(firstPart), othersReceipts: []),
            scope: .complete(types: StateTypeSelection(types: .all, members: .complete)))
        let facts = harness.facts
        let room = RoomEvents.room

        // Act
        let capabilities = try await harness.read { txn throws(StoreFailure) in try facts.capabilities(of: room, in: txn) }

        // Assert
        #expect(capabilities.kick(PowerRoom.bob) == .unknown(.power(.partialData)))
        #expect(capabilities.send(try EventType("m.room.message")) == .unknown(.power(.partialData)))
        #expect(capabilities.redact(.own) == .unknown(.power(.partialData)))
        #expect(capabilities.role(of: PowerRoom.bob) == .unknown(.partialData))
    }

    /// Once the account has left, every question is denied for that reason, however high its level still reads; a
    /// membership not known yet leaves allowed answers unknown and denied ones denied.
    @Test func aMembershipOtherThanJoinDeniesEveryAction() async throws {
        // Arrange
        let harness = try await RoomStateHarness.make()
        try await harness.apply(try RoomEvents.join(RoomEvents.fullSnapshot(try PowerRoom.stored(version: "10", levels: #"{"users":{"@me:example.org":100}}"#))))
        try await harness.applyOwnMembership(.left, room: RoomEvents.room)
        let facts = harness.facts
        let room = RoomEvents.room
        let undecided = try PowerRoom(version: .v10, levels: #"{"users":{"@me:example.org":50}}"#, membership: .unknown(.notYetLoaded)).capabilities()

        // Act
        let left = try await harness.read { txn throws(StoreFailure) in try facts.capabilities(of: room, in: txn) }

        // Assert
        let notJoined = CapabilityVerdict.denied(.notJoined(.left))
        #expect(left.send(try EventType("m.room.message")) == notJoined)
        #expect(left.sendState(try EventType("m.room.topic"), stateKey: "") == notJoined)
        #expect(left.invite(.notAMember) == notJoined)
        #expect(left.kick(PowerRoom.bob) == notJoined)
        #expect(left.ban(PowerRoom.bob) == notJoined)
        #expect(left.unban(PowerRoom.bob) == notJoined)
        #expect(left.redact(.own) == notJoined)
        #expect(left.assignableLevels(for: PowerRoom.bob) == .denied(.notJoined(.left)))
        #expect(undecided.kick(PowerRoom.bob) == .unknown(.membership(.notYetLoaded)))
        #expect(undecided.redact(.others) == .unknown(.membership(.notYetLoaded)))
        #expect(undecided.unban(PowerRoom.bob) == .unknown(.membership(.notYetLoaded)))
        #expect(undecided.sendState(try EventType("m.room.power_levels"), stateKey: "") == .unknown(.membership(.notYetLoaded)))
        #expect(undecided.powerLevelChange(to: try JSONDocument.parse(Array(#"{"users":{"@me:example.org":50,"@bob:example.org":60}}"#.utf8)).root)
            == .denied(.powerLevelChange(.userRaisedAboveOwn(PowerRoom.bob))))
    }

    /// Version 9 reads string integers as integers; version 10 refuses them, so its stored levels read as invalid and
    /// the answers are unknown.
    @Test func versionNineStringLevelsReadAsIntegersAndVersionTenOnesAreUnknown() async throws {
        // Arrange
        let strings = #"{"kick":"50","users":{"@me:example.org":"50"}}"#
        let nine = try await RoomStateHarness.make()
        let ten = try await RoomStateHarness.make()
        try await nine.apply(try RoomEvents.join(RoomEvents.fullSnapshot(try PowerRoom.stored(version: "9", levels: strings))))
        try await ten.apply(try RoomEvents.join(RoomEvents.fullSnapshot(try PowerRoom.stored(version: "10", levels: strings))))
        let facts = nine.facts
        let room = RoomEvents.room

        // Act
        let nineRead = try await nine.read { txn throws(StoreFailure) in try facts.capabilities(of: room, in: txn) }
        let tenRead = try await ten.read { txn throws(StoreFailure) in try facts.capabilities(of: room, in: txn) }

        // Assert
        #expect(nineRead.kick(PowerRoom.bob) == .allowed)
        #expect(tenRead.kick(PowerRoom.bob) == .unknown(.power(.partialData)))
    }

    /// The memo parses the power inputs again only when their rows change: a topic change reuses them, a new power
    /// levels event is parsed and changes the answer.
    @Test func theMemoReparsesOnlyWhenThePowerRowsChange() async throws {
        // Arrange
        let harness = try await RoomStateHarness.make()
        try await harness.apply(try RoomEvents.join(RoomEvents.fullSnapshot(try PowerRoom.stored(version: "10", levels: #"{"users":{"@me:example.org":50}}"#))))
        let memo = RoomPowerMemo()
        let facts = harness.facts
        let room = RoomEvents.room

        // Act
        let first = try await harness.read { txn throws(StoreFailure) in try facts.capabilities(of: room, in: txn, memo: memo).kick(PowerRoom.bob) }
        try await harness.apply(try RoomEvents.join(RoomEvents.after([try RoomEvents.state("m.room.topic", "", #"{"topic":"Second"}"#, id: "$topic2")])))
        let afterTopic = try await harness.read { txn throws(StoreFailure) in try facts.capabilities(of: room, in: txn, memo: memo).kick(PowerRoom.bob) }
        let parsedAfterTopic = memo.computations
        try await harness.apply(
            try RoomEvents.join(RoomEvents.after([try RoomEvents.state("m.room.power_levels", "", #"{"users":{"@me:example.org":0}}"#, id: "$power2")])))
        let afterDemotion = try await harness.read { txn throws(StoreFailure) in try facts.capabilities(of: room, in: txn, memo: memo).kick(PowerRoom.bob) }
        let parsedAfterDemotion = memo.computations

        // Assert
        #expect(first == .allowed)
        #expect(afterTopic == .allowed)
        #expect(parsedAfterTopic == 1)
        #expect(afterDemotion == .denied(.belowLevel(RequiredLevel(source: .kick, level: 50))))
        #expect(parsedAfterDemotion == 2)
    }

    /// A redaction rewrites the power-levels row's bytes under the same event, so the memo parses the row again and
    /// reads only the keys the room version keeps: in version 10 `invite` is stripped, so an invite level of 100 the
    /// account did not reach falls back to 0.
    @Test func aRedactedPowerLevelsEventIsParsedAgainFromItsRedactedBytes() async throws {
        // Arrange
        let fixture = try await RelationsFixture.make(rules: KnownRoomVersion.v10.rules)
        let room = RoomID.make("redacted-power")
        let me = RelationsFixture.alice
        let state = try [
            RoomEvents.state("m.room.create", "", #"{"room_version":"10"}"#, id: "$create", sender: me.rawValue, in: room),
            RoomEvents.state("m.room.member", me.rawValue, #"{"membership":"join"}"#, id: "$me", sender: me.rawValue, in: room),
            RoomEvents.state(
                "m.room.power_levels", "", #"{"invite":100,"users":{"\#(me.rawValue)":50}}"#, id: EventID.make("power").rawValue,
                sender: me.rawValue, in: room),
        ]
        let delta = try RoomEvents.join(RoomEvents.fullSnapshot(state), in: room)
        let facts = RoomFacts(account: me)
        let ingest = RoomStateIngest(account: me)
        try await SchemaFixture.write(fixture.writer) { txn throws(StoreFailure) in
            _ = try txn.isolated(.room(room)) { txn throws(StoreFailure) in
                try ingest.apply(delta, from: .stream(.incremental(.unobserved)), in: &txn)
            }
        }
        let memo = RoomPowerMemo()
        let before = try await fixture.read { txn throws(StoreFailure) in try facts.capabilities(of: room, in: txn, memo: memo).invite(.notAMember) }
        let parsedBefore = memo.computations

        // Act
        try await fixture.store([.redaction("redact-power", of: "power")], in: room)
        let after = try await fixture.read { txn throws(StoreFailure) in try facts.capabilities(of: room, in: txn, memo: memo).invite(.notAMember) }

        // Assert
        #expect(before == .denied(.belowLevel(RequiredLevel(source: .invite, level: 100))))
        #expect(parsedBefore == 1)
        #expect(after == .allowed)
        #expect(memo.computations == 2)
    }
}

extension RoomCapabilitiesTests {
    /// A room whose stored state holds a tombstone naming its replacement reads as upgraded, whatever the account's
    /// power; one without reads as not upgraded (DESIGN 3.8.5, CR-W14-20: voting and the other additions freeze there).
    @Test func aTombstoneNamingAReplacementReadsAsUpgraded() async throws {
        // Arrange
        let fixture = try await RelationsFixture.make(rules: KnownRoomVersion.v10.rules)
        let me = RelationsFixture.alice
        let old = RoomID.make("upgraded-old")
        let plain = RoomID.make("not-upgraded")
        func state(of room: RoomId, tombstone: Bool) throws -> [Decoded<TimelineEvent>] {
            var events = try [
                RoomEvents.state("m.room.create", "", #"{"room_version":"10"}"#, id: "$create-\(room.rawValue)", sender: me.rawValue, in: room),
                RoomEvents.state("m.room.member", me.rawValue, #"{"membership":"join"}"#, id: "$me-\(room.rawValue)", sender: me.rawValue, in: room),
                RoomEvents.state(
                    "m.room.power_levels", "", #"{"users":{"\#(me.rawValue)":100}}"#, id: "$power-\(room.rawValue)", sender: me.rawValue, in: room),
            ]
            if tombstone {
                events.append(
                    try RoomEvents.state(
                        "m.room.tombstone", "", #"{"body":"moved","replacement_room":"!new:example.org"}"#, id: "$tomb-\(room.rawValue)",
                        sender: me.rawValue, in: room))
            }
            return events
        }
        let facts = RoomFacts(account: me)
        let ingest = RoomStateIngest(account: me)
        for (room, tombstone) in [(old, true), (plain, false)] {
            let delta = try RoomEvents.join(RoomEvents.fullSnapshot(try state(of: room, tombstone: tombstone)), in: room)
            try await SchemaFixture.write(fixture.writer) { txn throws(StoreFailure) in
                _ = try txn.isolated(.room(room)) { txn throws(StoreFailure) in
                    try ingest.apply(delta, from: .stream(.incremental(.unobserved)), in: &txn)
                }
            }
        }

        // Act
        let read = try await fixture.read { txn throws(StoreFailure) in
            [try facts.capabilities(of: old, in: txn).upgrade, try facts.capabilities(of: plain, in: txn).upgrade]
        }

        // Assert
        #expect(read == [.upgraded, .notUpgraded])
    }
}

/// A room's power inputs built from JSON text, as the pure function takes them.
struct PowerRoom {
    /// The account.
    static let me = try! UserId("@me:example.org")
    /// The create event's sender.
    static let alice = try! UserId("@alice:example.org")
    /// A member.
    static let bob = try! UserId("@bob:example.org")
    /// A member (an additional creator where a test says so).
    static let carol = try! UserId("@carol:example.org")
    /// A member.
    static let dan = try! UserId("@dan:example.org")

    /// The room version's rules.
    let rules: RoomVersionRules
    /// The creators.
    let creators: RoomCreators
    /// The levels.
    let levels: RoomPowerLevels
    /// The account's membership.
    let membership: CapabilityMembership
    /// The room's encryption.
    let encryption: CapabilityEncryption

    /// A room of `version` created by Alice with `additional` creators (version 12) and the power levels `levels`.
    init(
        version: KnownRoomVersion, levels: String, additional: [UserId] = [], membership: CapabilityMembership = .joined,
        encryption: CapabilityEncryption = .unencrypted
    ) throws {
        rules = version.rules
        let extra = additional.map { "\"\($0.rawValue)\"" }.joined(separator: ",")
        let create = #"{"room_version":"\#(version.rawValue)","additional_creators":[\#(extra)]}"#
        creators = try rules.creators(createSender: Self.alice, content: try JSONDocument.parse(Array(create.utf8)).root)
        self.levels = try rules.powerLevels(from: try JSONDocument.parse(Array(levels.utf8)).root, creators: creators)
        self.membership = membership
        self.encryption = encryption
    }

    /// The capabilities of `user`.
    func capabilities(of user: UserId = PowerRoom.me) throws -> RoomCapabilities {
        RoomCapabilities(
            user: user, powerReading: .known(RoomPowerFacts(rules: rules, creators: creators, levels: levels)), membership: membership, encryption: encryption)
    }

    /// The complete state of a room of `version` created by Alice, joined by her and the account, with `levels` as its
    /// power levels or none.
    static func stored(version: String, levels: String?) throws -> [Decoded<TimelineEvent>] {
        try [
            RoomEvents.state("m.room.create", "", #"{"room_version":"\#(version)"}"#, id: "$create"),
            RoomEvents.state("m.room.member", "@alice:example.org", #"{"membership":"join"}"#, id: "$alice"),
            RoomEvents.state("m.room.topic", "", #"{"topic":"First"}"#, id: "$topic"),
            RoomEvents.state("m.room.member", "@me:example.org", #"{"membership":"join"}"#, id: "$me", sender: "@me:example.org"),
        ] + (levels.map { [try RoomEvents.state("m.room.power_levels", "", $0, id: "$power")] } ?? [])
    }
}
