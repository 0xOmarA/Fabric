import FabricAPI
import FabricCore
import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricSync
import Testing

/// A guest's room preview when its server refuses the token-less summary read (DC 9.10, ES 1.4.7): a guest's
/// coordinator sends `room_summary` without a token, a server may refuse it with `401 M_MISSING_TOKEN`
/// (`GuestTokenlessRefusalTests` holds the coordinator's side, `GuestServerInteropTests` tuwunel's answers), and
/// `DirectoryReader.previewSummary(of:via:)` then builds the preview from the room's state, which the guest list carries.
/// The reader runs over a scripted homeserver (`AdminServer`) advertising v1.15, where `room_summary` is stable: every
/// answer is the test's.
struct GuestPreviewSummaryTests {
    /// A world-readable room's summary read is refused `401 M_MISSING_TOKEN`: the preview reads `GET /rooms/{roomId}/state`
    /// once and shows the room's name, topic, join rule, guest access, world-readable history and joined members from it.
    /// A refusal for another reason (`403 M_FORBIDDEN`) reaches the caller as it is and reads no state.
    @Test func aRefusedTokenlessSummaryIsBuiltFromTheRoomsStateAndAnotherRefusalIsNot() async throws {
        // Arrange
        let device = OwnDevice(user: try UserId("@guest:fabric.test"), device: try DeviceId("GUESTDEVICE"), account: try AccountKey("00112233445566778899aabbccddeeff"))
        let room = try RoomId("!readable:fabric.test")
        let refusing = AdminServer()
        refusing.script(GetVersions.self, always: .json(#"{"versions":["v1.15"]}"#))
        refusing.script(GetRoomSummary.self, always: .failure(.rejected(.missingToken, status: 401)))
        refusing.script(GetRoomState.self, always: .json(Self.state))
        let forbidding = AdminServer()
        forbidding.script(GetVersions.self, always: .json(#"{"versions":["v1.15"]}"#))
        forbidding.script(GetRoomSummary.self, always: .failure(.rejected(.forbidden, status: 403)))
        forbidding.script(GetRoomState.self, always: .json(Self.state))

        // Act
        let preview = try await DirectoryReader(device: device, sender: refusing).previewSummary(of: .room(room), via: [])
        var other: NetworkFailure?
        do throws(NetworkFailure) {
            _ = try await DirectoryReader(device: device, sender: forbidding).previewSummary(of: .room(room), via: [])
        } catch {
            other = error
        }

        // Assert
        #expect(preview.id == room)
        #expect(preview.name == UserText("World readable"))
        #expect(preview.topic == UserText("Read me"))
        #expect(preview.joinRule == .public)
        #expect(preview.guestsCanJoin)
        #expect(preview.worldReadable)
        #expect(preview.joinedMembers == 1)
        #expect(refusing.count(of: GetRoomState.self) == 1)
        #expect(other == .rejected(.forbidden, status: 403))
        #expect(forbidding.count(of: GetRoomState.self) == 0)
    }

    /// The state of a world-readable public room that admits guests, with one joined member.
    private static let state = """
        [{"type":"m.room.create","state_key":"","sender":"@hosty:fabric.test","event_id":"$1","origin_server_ts":1,"content":{"room_version":"12"}},\
        {"type":"m.room.member","state_key":"@hosty:fabric.test","sender":"@hosty:fabric.test","event_id":"$2","origin_server_ts":2,\
        "content":{"membership":"join","displayname":"Hosty"}},\
        {"type":"m.room.join_rules","state_key":"","sender":"@hosty:fabric.test","event_id":"$3","origin_server_ts":3,"content":{"join_rule":"public"}},\
        {"type":"m.room.guest_access","state_key":"","sender":"@hosty:fabric.test","event_id":"$4","origin_server_ts":4,"content":{"guest_access":"can_join"}},\
        {"type":"m.room.history_visibility","state_key":"","sender":"@hosty:fabric.test","event_id":"$5","origin_server_ts":5,\
        "content":{"history_visibility":"world_readable"}},\
        {"type":"m.room.name","state_key":"","sender":"@hosty:fabric.test","event_id":"$6","origin_server_ts":6,"content":{"name":"World readable"}},\
        {"type":"m.room.topic","state_key":"","sender":"@hosty:fabric.test","event_id":"$7","origin_server_ts":7,"content":{"topic":"Read me"}}]
        """
}
