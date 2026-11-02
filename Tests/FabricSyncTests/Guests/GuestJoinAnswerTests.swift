import FabricAPI
import FabricCore
import FabricE2EE
import FabricSync
import FabricWork
import Testing

/// A join answered 502 (ES 1.4.7's join table, DC 9.10): for a guest, whose join goes by room ID without `via` servers,
/// the answer means its server had no one to ask, so `sync.membership` ends at once with the permanent failure the engine
/// records as `M_UNKNOWN`; a member's 502 stays a failure the engine retries.
@Suite
struct GuestJoinAnswerTests {
    /// The room joined.
    static let room = try! RoomId("!far:guests.example")

    /// A guest's join answered 502 is a permanent failure after one request.
    @Test func aGuestsJoinAnswered502EndsAtOnce() async throws {
        // Arrange
        let server = AdminServer()
        server.script(JoinRoomById.self, always: .failure(.serverUnavailable(status: 502)))
        let kind = MembershipKind(device: try Self.device(), sender: server, kinds: IntentKindRegistry(), route: .guest, versions: AdvertisedVersions.unknown)

        // Act
        let failure = await Self.failure(of: kind)

        // Assert
        #expect(failure == .classified(.permanent))
        #expect(server.count(of: JoinRoomById.self) == 1)
    }

    /// A member's join answered 502 keeps the failure class of a server that is unavailable, which the engine retries.
    @Test func aMembersJoinAnswered502IsRetried() async throws {
        // Arrange
        let server = AdminServer()
        server.script(JoinRoom.self, always: .failure(.serverUnavailable(status: 502)))
        let kind = MembershipKind(device: try Self.device(), sender: server, kinds: IntentKindRegistry(), route: .member, versions: AdvertisedVersions.unknown)
        let unavailable = try #require(NetworkFailure.serverUnavailable(status: 502).failureClass)

        // Act
        let failure = await Self.failure(of: kind)

        // Assert
        #expect(failure == .classified(unavailable))
        #expect(unavailable != .permanent)
    }

    /// The failure `kind`'s join request ends with, if any.
    private static func failure(of kind: MembershipKind) async -> RemoteFailure? {
        do throws(RemoteFailure) {
            _ = try await kind.runRemote(.request, MembershipCommand(room: room, action: .join(via: [])), trace: TraceID.random())
            return nil
        } catch {
            return error
        }
    }

    /// The account's device.
    private static func device() throws -> OwnDevice {
        OwnDevice(
            user: try UserId("@guest:guests.example"), device: try DeviceId("GUESTDEVICE"),
            account: try AccountKey("0123456789abcdef0123456789abcdef"))
    }
}
