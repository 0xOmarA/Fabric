import FabricAPI
import FabricAccount
import FabricCore
import FabricPresentation
import Testing

/// A guest's capabilities and the typed reasons its sentences are chosen from (ES 1.4.7, DC 9.10).
@Suite
struct GuestCapabilityTests {
    /// The "Offered to a guest" column of ES 1.4.7's table, row by row, copied here as the oracle; redaction and removing
    /// the display name depend on the version and are checked by `versionedActionsFollowTheAdvertisedVersion`.
    static let offeredToAGuest: Set<AccountAction> = [
        .sendText, .reply, .replyInThread, .react, .edit, .poll, .location, .sticker,
        .joinRoom, .acceptInvite, .joinSuccessor, .preview, .leave, .declineInvite, .invite, .removeMember, .ban, .unban,
        .changeRoomSettings, .removeRoomPhoto,
        .markRead, .markUnread,
        .localSearch, .browseDirectory, .viewProfile, .jumpToEvent,
        .placeCall,
        .setDisplayName, .listDevices, .renameDevice, .exportKeys, .importKeys, .showOnline, .verifyOtherDevice,
        .localNotificationSettings, .localSettings,
    ]
    /// The actions offered to a guest only from a version.
    static let versioned: Set<AccountAction> = [.redact, .removeDisplayName]

    /// On a server advertising v1.19 a guest is offered exactly the table's "Offered" column and the versioned entries,
    /// and every other action needs a full account; an unknown access code is a guest's; a member is offered everything.
    @Test func guestCapabilitiesFollowTheEdgeTable() {
        // Arrange
        let versions = Knowledge.known(SupportedVersions(versions: ["v1.1", "v1.19"]))
        let guest = AccountCapabilities(access: .guest, versions: versions)
        let unknown = AccountCapabilities(access: .unknown(9), versions: versions)
        let member = AccountCapabilities(access: .member, versions: .unknown(.notYetLoaded))

        // Act
        let guestOffered = Set(AccountAction.allCases.filter { guest.availability(of: $0) == .offered })
        let unknownOffered = Set(AccountAction.allCases.filter { unknown.availability(of: $0) == .offered })
        let memberRefused = AccountAction.allCases.filter { member.availability(of: $0) != .offered }

        // Assert
        #expect(guestOffered == Self.offeredToAGuest.union(Self.versioned))
        #expect(unknownOffered == guestOffered)
        #expect(memberRefused.isEmpty)
    }

    /// Removing the display name is offered from v1.16 and redaction from v1.18: on v1.15 neither, on v1.17 only the
    /// display name, on v1.19 both; with the versions unknown neither.
    @Test(arguments: [
        VersionCase(advertised: .known(SupportedVersions(versions: ["v1.15"])), removeDisplayName: .needsFullAccount, redact: .needsFullAccount),
        VersionCase(advertised: .known(SupportedVersions(versions: ["v1.17"])), removeDisplayName: .offered, redact: .needsFullAccount),
        VersionCase(advertised: .known(SupportedVersions(versions: ["v1.19"])), removeDisplayName: .offered, redact: .offered),
        VersionCase(advertised: .unknown(.notYetLoaded), removeDisplayName: .needsFullAccount, redact: .needsFullAccount),
    ])
    func versionedActionsFollowTheAdvertisedVersion(_ entry: VersionCase) {
        // Arrange
        let guest = AccountCapabilities(access: .guest, versions: entry.advertised)

        // Act
        let removal = guest.availability(of: .removeDisplayName)
        let redaction = guest.availability(of: .redact)

        // Assert
        #expect(removal == entry.removeDisplayName)
        #expect(redaction == entry.redact)
    }

    /// The join failure table of ES 1.4.7: a 403 in a room whose guest access is not known to be `can_join` is the room
    /// not allowing guests; a 403 with `can_join` is unreachable when the join rule lets the guest in and the member's
    /// refusal when it does not; a 404, `M_UNKNOWN` or 502 is unreachable whatever the guest access; anything else keeps
    /// its own wording.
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
        #expect(offline == .other(.cancelled))
    }

    /// A leave the guest itself sent, which this device did not request, in a room no longer `can_join` is the room
    /// stopping guests; a leave another user sent is a removal with its reason even there; the guest's own requested
    /// leave, a leave in a `can_join` room and a member's leave are plain leaves.
    @Test func aGuestLeaveTheServerWroteIsWordedAsTheRoomStoppingGuests() throws {
        // Arrange
        let own = try UserId("@guest:guests.example")
        let moderator = try UserId("@nio:guests.example")
        let reason = UserText("spam")
        let departure = { (sender: UserId, access: TokenAccess, guestAccess: KnownGuestAccess, requested: Bool) in
            RoomDeparture.of(leaveSender: sender, own: own, reason: reason, access: access, guestAccess: guestAccess, requestedHere: requested)
        }

        // Act
        let stopped = departure(own, .guest, .otherOrUnknown, false)
        let removed = departure(moderator, .guest, .otherOrUnknown, false)
        let requested = departure(own, .guest, .otherOrUnknown, true)
        let stillAllowed = departure(own, .guest, .canJoin, false)
        let memberLeave = departure(own, .member, .otherOrUnknown, false)

        // Assert
        #expect(stopped == .roomStoppedAllowingGuests)
        #expect(removed == .removed(by: moderator, reason: reason))
        #expect(requested == .left)
        #expect(stillAllowed == .left)
        #expect(memberLeave == .left)
    }

    /// `M_MISSING_TOKEN`, a 401 and a 403 refuse a token-less read; a 404, a 500 and an offline failure do not.
    @Test func tokenlessRefusalsAreTheMissingTokenCodesOnly() {
        // Arrange
        let refusing: [NetworkFailure] = [.rejected(.missingToken, status: 401), .rejected(.forbidden, status: 401), .rejected(.forbidden, status: 403)]
        let other: [NetworkFailure] = [.rejected(.notFound, status: 404), .serverUnavailable(status: 500), .cancelled]

        // Act
        let refused = refusing.map(GuestTokenlessRefusal.refusesTokenlessRead)
        let notRefused = other.map(GuestTokenlessRefusal.refusesTokenlessRead)

        // Assert
        #expect(refused == [true, true, true])
        #expect(notRefused == [false, false, false])
    }
}

/// One advertised version and what a guest is offered on it.
struct VersionCase: Sendable, CustomTestStringConvertible {
    /// The versions.
    let advertised: Knowledge<SupportedVersions>
    /// Removing the display name.
    let removeDisplayName: ActionAvailability
    /// Redaction.
    let redact: ActionAvailability

    /// The versions, for the test's name.
    var testDescription: String {
        switch advertised {
        case .known(let versions): "\(versions.versions)"
        case .confirmedAbsent, .unknown, .unavailable: "unknown"
        }
    }
}
