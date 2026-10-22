import FabricAPI
import FabricCore
import FabricSync
import FabricWork
import Testing

/// A guest's failed join is worded from the code and what the account knows of the room (ES 1.4.7's join table, DC
/// 9.10): a request's failure as the window sees it, and a join intent's stored end as the window and a notification's
/// alert read it later.
@Suite
struct GuestJoinFailureTests {
    /// A 403 in a room whose guest access is not known to be `can_join` is the room not allowing guests; a 403 with
    /// `can_join` is unreachable when the join rule lets the guest in and the member's refusal when it does not; a 404,
    /// `M_UNKNOWN` or 502 is unreachable whatever the guest access; anything else keeps a member's wording.
    @Test func guestJoinFailuresAreClassifiedByCodeAndKnownGuestAccess() throws {
        // Arrange
        let server = try ServerName("guests.example")
        let forbidden = NetworkFailure.rejected(.forbidden, status: 403)
        let classify = { (failure: NetworkFailure, access: KnownGuestAccess, rule: KnownJoinRule) in
            GuestJoinFailure.classify(failure, guestAccess: access, joinRule: rule, server: server)
        }

        // Act
        let unknownAccess = classify(forbidden, .otherOrUnknown, .letsTheGuestIn)
        let canJoinOpen = classify(forbidden, .canJoin, .letsTheGuestIn)
        let canJoinInviteOnly = classify(forbidden, .canJoin, .refuses(.invitationOnly))
        let notFound = classify(.rejected(.notFound, status: 404), .otherOrUnknown, .letsTheGuestIn)
        let unknownCode = classify(.rejected(.unknown, status: 500), .canJoin, .refuses(.banned))
        let noServer = classify(.serverUnavailable(status: 502), .otherOrUnknown, .letsTheGuestIn)
        let offline = classify(.cancelled, .otherOrUnknown, .letsTheGuestIn)

        // Assert
        #expect(unknownAccess == .roomDoesNotAllowGuests)
        #expect(canJoinOpen == .unreachableFromGuest(server))
        #expect(canJoinInviteOnly == .memberRefusal(.invitationOnly))
        #expect(notFound == .unreachableFromGuest(server))
        #expect(unknownCode == .unreachableFromGuest(server))
        #expect(noServer == .unreachableFromGuest(server))
        #expect(offline == .notGuestSpecific)
    }

    /// A join intent keeps the code, not the status: `M_FORBIDDEN` and `M_GUEST_ACCESS_FORBIDDEN` read as the 403 rows
    /// (decided by the known guest access and join rule), `M_NOT_FOUND` and `M_UNKNOWN` as a room the guest's server
    /// cannot reach, and any other code or end (a give-up, a cancellation) keeps a member's wording.
    @Test func storedJoinEndsAreClassifiedByTheirCode() throws {
        // Arrange
        let server = try ServerName("guests.example")
        let unknown = GuestJoinKnowledge(guestAccess: .otherOrUnknown, joinRule: .letsTheGuestIn)
        let open = GuestJoinKnowledge(guestAccess: .canJoin, joinRule: .letsTheGuestIn)
        let banned = GuestJoinKnowledge(guestAccess: .canJoin, joinRule: .refuses(.banned))
        let classify = { (code: String, knowledge: GuestJoinKnowledge) throws in
            GuestJoinFailure.classify(stored: .rejected(try ErrorCode(code)), knowledge: knowledge, server: server)
        }

        // Act
        let forbidden = try classify("M_FORBIDDEN", unknown)
        let guestForbidden = try classify("M_GUEST_ACCESS_FORBIDDEN", unknown)
        let unreachable = try classify("M_FORBIDDEN", open)
        let refused = try classify("M_FORBIDDEN", banned)
        let notFound = try classify("M_NOT_FOUND", open)
        let unknownCode = try classify("M_UNKNOWN", banned)
        let limited = try classify("M_LIMIT_EXCEEDED", unknown)
        let gaveUp = GuestJoinFailure.classify(stored: .gaveUp, knowledge: unknown, server: server)
        let merged = unknown.merging(.canJoin)

        // Assert
        #expect(forbidden == .roomDoesNotAllowGuests)
        #expect(guestForbidden == .roomDoesNotAllowGuests)
        #expect(unreachable == .unreachableFromGuest(server))
        #expect(refused == .memberRefusal(.banned))
        #expect(notFound == .unreachableFromGuest(server))
        #expect(unknownCode == .unreachableFromGuest(server))
        #expect(limited == .notGuestSpecific)
        #expect(gaveUp == .notGuestSpecific)
        #expect(merged == open)
    }
}
