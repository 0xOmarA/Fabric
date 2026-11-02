import FabricAPI
import FabricCore
import FabricJSON
import FabricSync
import FabricTestTime
import Testing

@testable import FabricUI

/// The entry rules of the room forms (W12.1, W12.2, W14.10; R052, R058, R060, R022, owner decision 3): a topic over
/// `RoomTopicLimit` is refused on every path and one at the limit (counted in characters) is kept, the join-rule picker
/// lists only what the room's version has, New Room refuses options the server does not offer, and the space explorer
/// lists and joins a room once however many pages repeat it.
@MainActor
struct RoomAdminEntryRulesTests {
    /// A room of the scenarios.
    nonisolated static let room = try! RoomId("!lobby:example.org")
    /// A space.
    nonisolated static let space = try! RoomId("!space:example.org")
    /// The settings the room has.
    nonisolated static let current = RoomSettings(name: "Plans", topic: "Weekly", joinRule: .invite, history: .shared, encrypted: false, guests: .notAllowed)

    /// A topic of `count` thumbs-up emoji with a skin-tone modifier: one character, two scalars and eight bytes each.
    nonisolated static func topic(characters count: Int) -> String {
        String(repeating: "\u{1F44D}\u{1F3FD}", count: count)
    }

    /// Room Settings refuses a topic one character over the limit without asking the editor, while a topic of exactly
    /// the limit, counted in characters rather than scalars or bytes, is saved.
    @Test func topicOverTheLimitIsRefusedInRoomSettingsAndOneAtTheLimitIsSaved() async {
        // Arrange
        let gateways = ScriptedRoomGateways()
        let model = RoomSettingsModel(room: Self.room, settings: Self.current, editor: gateways, time: ManualTimeSource().timeSource)
        let over = Self.topic(characters: RoomTopicLimit.maximum + 1)
        let atLimit = Self.topic(characters: RoomTopicLimit.maximum)
        let draft = { (topic: String) in
            RoomSettings(name: "Plans", topic: topic, joinRule: .invite, history: .shared, encrypted: false, guests: .notAllowed)
        }

        // Act
        model.save(draft(over))
        let refused = await awaitState(of: model) { if case .saved = $0 { true } else { false } }
        model.dismiss()
        model.save(draft(atLimit))
        let saved = await awaitState(of: model) { if case .saved = $0 { true } else { false } }

        // Assert
        #expect(refused == .saved([RoomSettingResult(change: .topic(over), outcome: .refused(.topicTooLong(maximum: 1_000)))]))
        #expect(saved == .saved([RoomSettingResult(change: .topic(atLimit), outcome: .applied)]))
        #expect(gateways.asked == ["apply \(RoomSettingChange.topic(atLimit))"])
        #expect(RoomCopy.result(RoomSettingResult(change: .topic(over), outcome: .refused(.topicTooLong(maximum: 1_000)))) == "Topic: A topic can have at most 1000 characters.")
    }

    /// New Room refuses a topic over the limit and keeps one at it.
    @Test func topicOverTheLimitIsRefusedAtCreation() throws {
        // Arrange
        let fields = { (topic: String) in
            CreateRoomFields(name: "Plans", topic: topic, visibility: .privateRoom, encrypted: true, address: "", invitees: "", isSpace: false)
        }

        // Act
        let over = CreateRoomModel.spec(fields(Self.topic(characters: RoomTopicLimit.maximum + 1)), offer: .plainRoomsOnly)
        let atLimit = CreateRoomModel.spec(fields(Self.topic(characters: RoomTopicLimit.maximum)), offer: .plainRoomsOnly)

        // Assert
        #expect(over == .failure(CreateRoomFailure(problems: [.topicTooLong(maximum: 1_000)])))
        #expect((try? atLimit.get())?.topic == Self.topic(characters: RoomTopicLimit.maximum))
    }

    /// A space-members room and co-creators are refused when the server does not offer them and kept in the spec when
    /// it does; a co-creator that is not a Matrix ID is named.
    @Test func newRoomOptionsFollowTheServersOffer() throws {
        // Arrange
        let fields = CreateRoomFields(
            name: "Plans", topic: "", visibility: .privateRoom, encrypted: true, address: "", invitees: "", isSpace: false, joining: .spaceMembers(Self.space),
            place: .inSpace(Self.space), coCreators: "@bob:example.org")
        let offered = RoomCreationOffer(spaceMembers: .offered, coCreators: .offered)
        let typo = CreateRoomFields(
            name: "Plans", topic: "", visibility: .privateRoom, encrypted: true, address: "", invitees: "", isSpace: false, coCreators: "bob")

        // Act
        let refused = CreateRoomModel.spec(fields, offer: .plainRoomsOnly)
        let accepted = CreateRoomModel.spec(fields, offer: offered)
        let invalid = CreateRoomModel.spec(typo, offer: offered)

        // Assert
        #expect(refused == .failure(CreateRoomFailure(problems: [.restrictionNotOffered, .coCreatorsNotOffered])))
        let spec = try accepted.get()
        #expect(spec.joining == .spaceMembers(Self.space))
        #expect(spec.place == .inSpace(Self.space))
        #expect(spec.coCreators == [try UserId("@bob:example.org")])
        #expect(invalid == .failure(CreateRoomFailure(problems: [.coCreatorInvalid("bob")])))
    }

    /// The picker lists the version's rules: a version 6 room only invite and public, a version 10 room in a restricted
    /// state also knock and both restricted rules with its rooms, a restricted room in a list without restricted rules
    /// shows its rule as it is, and a rule this build does not know is shown as itself.
    @Test func joinRulePickerListsOnlyTheVersionsRules() {
        // Arrange
        let gateways = ScriptedRoomGateways()
        let time = ManualTimeSource().timeSource
        let versionSix = RoomSettingsModel(room: Self.room, settings: Self.current, joinRules: [.invite, .publicRoom], editor: gateways, time: time)
        let versionTen = RoomSettingsModel(
            room: Self.room, settings: Self.current, joinRules: [.invite, .publicRoom, .knock, .restricted, .knockRestricted], editor: gateways, time: time)

        // Act
        let six = versionSix.pickableJoinRules(current: .invite)
        let tenRestricted = versionTen.pickableJoinRules(current: .restricted([Self.space]))
        let tenInvite = versionTen.pickableJoinRules(current: .invite)
        let sixRestricted = versionSix.pickableJoinRules(current: .restricted([Self.space]))
        let unknown = versionSix.pickableJoinRules(current: .unrecognised("org.example.vouched"))

        // Assert
        #expect(six == [.invite, .publicRoom])
        #expect(tenRestricted == [.invite, .publicRoom, .knock, .restricted([Self.space]), .knockRestricted([Self.space])])
        #expect(tenInvite == [.invite, .publicRoom, .knock])
        #expect(sixRestricted == [.invite, .publicRoom, .restricted([Self.space])])
        #expect(unknown == [.invite, .publicRoom, .unrecognised("org.example.vouched")])
    }

    /// A room the server lists on two pages, once as a child and once as a grandchild, is shown once, and Join All
    /// joins it once.
    @Test func repeatedGrandchildIsShownOnceAndJoinedOnce() async throws {
        // Arrange
        let repeated = try RoomId("!repeated:example.org")
        let other = try RoomId("!other:example.org")
        let child: @Sendable (RoomId) -> SpaceChild = { id in SpaceChild(id: id, name: nil, topic: nil, memberCount: 1, isSpace: false, joined: false) }
        var script = ScriptedRoomGateways.Script()
        script.children = { after in
            after == nil
                ? .page(SpaceChildrenPage(children: [child(repeated)], nextBatch: "p2"))
                : .page(SpaceChildrenPage(children: [child(other), child(repeated)], nextBatch: nil))
        }
        script.join = { _ in .queued }
        let gateways = ScriptedRoomGateways(script)
        let model = SpaceExplorerModel(space: Self.space, browser: gateways, time: ManualTimeSource().timeSource)

        // Act
        model.load()
        _ = await awaitState(of: model) { $0.activity == .idle && $0.hasMore }
        model.loadMore()
        let listed = await awaitState(of: model) { $0.activity == .idle && !$0.hasMore }
        model.joinAll()
        let joined = await awaitState(of: model) { if case .joinedAll = $0.notice { true } else { false } }

        // Assert
        #expect(listed.children.map(\.id) == [repeated, other])
        #expect(joined.notice == .joinedAll(JoinAllReport(joined: 0, queued: 2, failed: [], unfinished: 0)))
        #expect(gateways.asked.filter { $0.hasPrefix("join") } == ["join !repeated:example.org", "join !other:example.org"])
    }

    /// What New Room offers follows the room versions the server lists as stable: a server with version 9 but not 12
    /// offers a space-members room and no co-creators, one with version 12 offers both, one creating in version 6 only
    /// offers neither, and one whose capabilities are not read offers nothing beyond a plain room.
    @Test func creationOfferFollowsTheServersRoomVersions() throws {
        // Arrange
        let versions = { (json: String) throws -> RoomCreationVersions in
            RoomCreationVersions(capabilities: .known(try ServerCapabilities(json: try JSONDocument.parse(Array(json.utf8)).root)))
        }
        let restricted = try versions(#"{"capabilities":{"m.room_versions":{"default":"6","available":{"6":"stable","9":"stable","12":"unstable"}}}}"#)
        let current = try versions(#"{"capabilities":{"m.room_versions":{"default":"11","available":{"11":"stable","12":"stable"}}}}"#)
        let old = try versions(#"{"capabilities":{"m.room_versions":{"default":"6","available":{"6":"stable"}}}}"#)

        // Act
        let offers = [
            RoomCreationOffer(restricted), RoomCreationOffer(current), RoomCreationOffer(old),
            RoomCreationOffer(RoomCreationVersions(capabilities: .unknown(.notYetLoaded))),
        ]

        // Assert
        #expect(
            offers == [
                RoomCreationOffer(spaceMembers: .offered, coCreators: .notOffered), RoomCreationOffer(spaceMembers: .offered, coCreators: .offered),
                .plainRoomsOnly, .plainRoomsOnly,
            ])
    }

    /// In a room whose received topic is four times the entry limit, saving a new name asks the editor for the name
    /// alone and saves it: the limit never refuses a topic the user did not touch.
    @Test func unrelatedSaveInARoomWithALongReceivedTopicSendsOnlyThatChange() async {
        // Arrange
        let gateways = ScriptedRoomGateways()
        let received = String(repeating: "word ", count: 800)
        let settings = RoomSettings(name: "Plans", topic: received, joinRule: .invite, history: .shared, encrypted: false, guests: .notAllowed)
        let model = RoomSettingsModel(room: Self.room, settings: settings, editor: gateways, time: ManualTimeSource().timeSource)

        // Act
        model.save(RoomSettings(name: "Renamed", topic: received, joinRule: .invite, history: .shared, encrypted: false, guests: .notAllowed))
        let saved = await awaitState(of: model) { if case .saved = $0 { true } else { false } }

        // Assert
        #expect(saved == .saved([RoomSettingResult(change: .name("Renamed"), outcome: .applied)]))
        #expect(gateways.asked == ["apply \(RoomSettingChange.name("Renamed"))"])
    }
}
