import FabricAPI
import FabricAccount
import FabricCore
import FabricPresentation
import FabricProtocol
import FabricStore
import FabricSync
import FabricWork
import FabricTestTime
import Testing

@testable import FabricUI

/// The directory and the space explorer: paging, stale results, joining, and "Join all".
@MainActor
struct DirectoryAndSpaceTests {
    /// A directory room.
    nonisolated private static func summary(_ id: Int) -> PublicRoomSummary {
        PublicRoomSummary(
            id: try! RoomId("!r\(id):example.org"), name: UserText("Room \(id)"), topic: nil, alias: nil, memberCount: id, worldReadable: false,
            joinRule: nil)
    }

    /// A child of a space.
    nonisolated private static func child(_ id: Int, joined: Bool = false) -> SpaceChild {
        SpaceChild(id: try! RoomId("!c\(id):example.org"), name: UserText("Child \(id)"), topic: nil, memberCount: id, isSpace: false, joined: joined)
    }

    /// A room id of the scenarios.
    nonisolated private static func id(_ text: String) -> RoomId {
        try! RoomId(text)
    }

    /// A directory room of `rule`.
    nonisolated private static func room(_ name: String, rule: JoinRule?) -> PublicRoomSummary {
        PublicRoomSummary(
            id: try! RoomId("!\(name):example.org"), name: UserText(name), topic: nil, alias: nil, memberCount: 2, worldReadable: false, joinRule: rule)
    }

    /// The model of a directory listing `rooms` through `gateways`, for an account of `capabilities`, once listed.
    private static func listed(
        _ rooms: [PublicRoomSummary], through gateways: ScriptedRoomGateways, capabilities: LiveCapabilities = LiveCapabilities(.member)
    ) async -> DirectoryModel {
        let model = DirectoryModel(directory: gateways, capabilities: capabilities, time: ManualTimeSource().timeSource)
        model.search(text: "", server: nil)
        _ = await awaitState(of: model) { $0.activity == .idle && $0.rooms.count == rooms.count }
        return model
    }

    /// A refused restricted join, as the backend reads it.
    nonisolated private static let forbidden = JoinRefusal(intent: .random(), reason: .rejected(try! ErrorCode("M_FORBIDDEN")), guest: .notGuestSpecific)

    /// Each row offers what its join rule gives (the rule the preview pane shares, as DESIGN [C14] words it for a
    /// directory entry): Join for no rule, `public` and `restricted`, Ask to Join for `knock` and for
    /// `knock_restricted` (whose allowed rooms a directory entry never states), and no button for a room that needs an
    /// invitation; a guest, who is not offered knocking, gets the full-account explanation in place of Ask to Join.
    /// Each row's rule action is the preview's for the same rule.
    @Test(.timeLimit(.minutes(1))) func rowsOfferWhatTheirJoinRuleGives() async {
        // Arrange
        let rules: [JoinRule?] = [nil, .public, .knock, .restricted, .knockRestricted, .invite, .private, .unknown("org.example.future")]
        let rooms = rules.enumerated().map { Self.room("rule\($0.offset)", rule: $0.element) }
        var script = ScriptedRoomGateways.Script()
        script.search = { _, _ in .page(DirectoryPage(rooms: rooms, nextBatch: nil)) }
        let member = await Self.listed(rooms, through: ScriptedRoomGateways(script))
        let guest = await Self.listed(
            rooms, through: ScriptedRoomGateways(script),
            capabilities: LiveCapabilities(AccountCapabilities(access: .guest, versions: .known(SupportedVersions(versions: ["v1.19"])))))

        // Act
        let memberOffers = rooms.map { member.offer(for: $0) }
        let guestOffers = rooms.map { guest.offer(for: $0) }
        let previews = rooms.map { room in
            UnjoinedRoomPreview(
                summary: RoomPreviewSummary(
                    id: room.id, name: nil, topic: nil, alias: nil, joinedMembers: 2, worldReadable: false, guestsCanJoin: false, avatar: nil,
                    joinRule: room.joinRule, allowedRooms: [], roomType: nil, roomVersion: "11", membership: nil),
                content: .notPeekable
            ).action
        }

        // Assert
        #expect(memberOffers == [.join, .join, .askToJoin, .join, .askToJoin, .needsInvitation, .needsInvitation, .needsInvitation])
        #expect(
            guestOffers == [.join, .join, .needsFullAccount(.knock), .join, .needsFullAccount(.knock), .needsInvitation, .needsInvitation, .needsInvitation])
        #expect(previews == rooms.map { RoomPreviewAction($0.joinAction) })
    }

    /// Joining a knock room from the directory knocks instead of joining, and Ask to Join sends the trimmed message as
    /// the reason; the room then reads Request sent and is not asked again.
    @Test(.timeLimit(.minutes(1))) func knockRoomsAreKnockedOnWithTheMessage() async {
        // Arrange
        let plain = Self.room("plain", rule: .knock)
        let worded = Self.room("worded", rule: .knock)
        var script = ScriptedRoomGateways.Script()
        script.search = { _, _ in .page(DirectoryPage(rooms: [plain, worded], nextBatch: nil)) }
        script.enter = { _, _ in .knocked }
        let gateways = ScriptedRoomGateways(script)
        let model = await Self.listed([plain, worded], through: gateways)

        // Act
        model.join(plain)
        _ = await awaitState(of: model) { $0.knocked.count == 1 && $0.activity == .idle }
        model.knock(worded, message: "  Hi, I'm Sam  ")
        let knocked = await awaitState(of: model) { $0.knocked.count == 2 && $0.activity == .idle }
        model.knock(worded, message: "again")

        // Assert
        #expect(gateways.asked.filter { !$0.hasPrefix("search") } == ["knock !plain:example.org", "knock !worded:example.org (Hi, I'm Sam)"])
        #expect(knocked.knocked == [plain.id, worded.id])
        #expect(knocked.joined.isEmpty)
        #expect(model.offer(for: worded) == .requestSent)
    }

    /// A room that needs an invitation is handed to the backend as such, which sends nothing and answers so; the form
    /// says an invitation is needed. Knocking is never offered for it, so asking to join it asks nothing.
    @Test(.timeLimit(.minutes(1))) func inviteOnlyRoomsSayAnInvitationIsNeeded() async {
        // Arrange
        let closed = Self.room("closed", rule: .invite)
        var script = ScriptedRoomGateways.Script()
        script.search = { _, _ in .page(DirectoryPage(rooms: [closed], nextBatch: nil)) }
        script.enter = { _, action in action == .needsInvitation ? .needsInvitation : .joined }
        let gateways = ScriptedRoomGateways(script)
        let model = await Self.listed([closed], through: gateways)

        // Act
        model.knock(closed, message: "please")
        let afterKnock = gateways.asked.count
        model.join(closed)
        let answered = await awaitState(of: model) { $0.notice != nil }

        // Assert
        #expect(afterKnock == 1)
        #expect(gateways.asked.filter { !$0.hasPrefix("search") } == ["invitation !closed:example.org"])
        #expect(answered.notice == .needsInvitation)
        #expect(answered.joined.isEmpty)
        #expect(answered.knocked.isEmpty)
    }

    /// Joining a `knock_restricted` room applies its restricted rule; when the server refuses that join, the form says
    /// the user can ask instead, the row still offers Ask to Join, and asking knocks. A guest, who is not offered
    /// knocking, sees the refusal instead.
    @Test(.timeLimit(.minutes(1))) func refusedRestrictedJoinOffersTheKnock() async {
        // Arrange
        let room = Self.room("either", rule: .knockRestricted)
        var script = ScriptedRoomGateways.Script()
        script.search = { _, _ in .page(DirectoryPage(rooms: [room], nextBatch: nil)) }
        script.enter = { _, action in action == .knock ? .knocked : .knockOffered(Self.forbidden) }
        let gateways = ScriptedRoomGateways(script)
        let guestGateways = ScriptedRoomGateways(script)
        let model = await Self.listed([room], through: gateways)
        let guest = await Self.listed(
            [room], through: guestGateways,
            capabilities: LiveCapabilities(AccountCapabilities(access: .guest, versions: .known(SupportedVersions(versions: ["v1.19"])))))

        // Act
        let before = model.offer(for: room)
        model.join(room)
        let refused = await awaitState(of: model) { $0.notice != nil }
        let offered = model.offer(for: room)
        model.knock(room, message: "")
        let knocked = await awaitState(of: model) { !$0.knocked.isEmpty }
        guest.join(room)
        let guestRefused = await awaitState(of: guest) { $0.notice != nil }

        // Assert
        #expect(before == .askToJoin)
        #expect(refused.notice == .knockOffered(room.id))
        #expect(offered == .askToJoin)
        #expect(knocked.knocked == [room.id])
        #expect(gateways.asked.filter { !$0.hasPrefix("search") } == ["join !either:example.org", "knock !either:example.org"])
        #expect(guestRefused.notice == .joinRefused(Self.forbidden))
        #expect(guest.offer(for: room) == .needsFullAccount(.knock))
    }

}
