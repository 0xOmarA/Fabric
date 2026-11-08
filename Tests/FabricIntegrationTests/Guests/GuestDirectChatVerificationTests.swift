import FabricAPI
import FabricCore
import FabricE2EE
import FabricProtocol
import FabricRuntime
import FabricSync
import FabricTestScratchTesting
import FabricTestServer
import FabricTestStore
import FabricWork
import Testing

/// A guest verifies a member in their direct chat (EI 1.24, 1.36, ES 1.4.7): the request goes into the chat, the guest
/// offers `m.sas.v1` only, nothing is posted into a group room and nothing signed is uploaded. The guest's Mac and the
/// member's Mac share one `MemoryHomeserver` (`ServerModel`, its guest gate strict for v1.19) and one manual clock; each
/// account is owned by the production app `ProcessRuntime` of its own Mac, every request going through that Mac's
/// production `RequestCoordinator`, and every step goes through the production verification commands. Both share
/// Hosty's encrypted group room. The same flow by to-device message, with no direct chat, is
/// `FabricRuntimeTests.GuestVerificationTests`'.
@Suite(.scratchDirectory)
struct GuestDirectChatVerificationTests {
    /// The member opens a direct chat with the guest, which the guest joins; then `initiator` starts a verification with
    /// `.user` of the other. Both flows go into the direct chat, the guest's offer is `m.sas.v1` alone (its `ready` when
    /// the member started, its request when it started), both sides show the same three numbers and end verified, and the
    /// guest holds the member's master key verified locally (a held verification, EI 1.23). Over the flow the guest
    /// uploads no signature or cross-signing key, sends nothing into the group room, every request with its token is on
    /// the spec's guest list for v1.19, and the server refused none.
    @Test(arguments: [DirectChatInitiator.member, .guest])
    func aVerificationBetweenAGuestAndAMemberWithADirectChatGoesIntoTheChatAndTheGuestOffersOnlySas(_ initiator: DirectChatInitiator) async throws {
        // Arrange
        let mac = try LifecycleMac(upgrade: .asTuwunel)
        mac.advertise(DirectChatRound.versions)
        mac.model.setGuestGate(.strict(try GuestTokenRequests.oracle.get(), advertising: DirectChatRound.advertised))
        let guest = try await GuestSeed.signIn(on: mac)
        let member = try await MemberSeed.signIn("member", sharingServerOf: mac)

        // Act
        let round = try await DirectChatRound.run(initiator, guest: guest, member: member, on: mac)

        // Assert
        #expect(round.end.transports == [.inRoom(round.direct), .inRoom(round.direct)])
        #expect(round.guestMethods == [.sasV1])
        #expect(round.end.decimals.count == 2)
        #expect(round.end.decimals[0] != nil)
        #expect(round.end.decimals[0] == round.end.decimals[1])
        #expect(round.end.verified == [true, true])
        #expect(round.guestPinOfMember == .verified)
        #expect(round.signingUploads == [])
        #expect(round.groupSends == [])
        #expect(round.unlisted == [])
        #expect(round.refused == 0)
        #expect(round.ledgerViolations == [])
    }
}

/// Which side starts the flow.
enum DirectChatInitiator: Sendable, CustomTestStringConvertible {
    /// The guest.
    case guest
    /// The member.
    case member

    /// The case's name in the test report.
    var testDescription: String {
        "\(self)"
    }
}

/// The direct chat's verification and what the guest sent during it.
struct DirectChatRound: Sendable {
    /// What the server advertises.
    static let versions = ["v1.1", "v1.2", "v1.19"]
    /// The newest of them, the guest list's version.
    static let advertised = SpecVersion(major: 1, minor: 19)

    /// The direct chat.
    let direct: RoomId
    /// How the flow ended.
    let end: SasEnd
    /// The methods the guest offered, as the member's flow read them.
    let guestMethods: [VerificationMethod]
    /// How the guest's store holds the member's master key.
    let guestPinOfMember: PinState?
    /// The guest's signature and cross-signing uploads during the flow.
    let signingUploads: [String]
    /// The guest's sends into the group room during the flow.
    let groupSends: [String]
    /// The guest-token requests of the flow the spec's guest list does not give a guest.
    let unlisted: [String]
    /// The guest requests the server's strict gate refused over the whole run.
    let refused: Int
    /// The guest Mac's registry ledger's violations.
    let ledgerViolations: [String]

    /// Both Macs' apps own their accounts and join Hosty's group room, the member opens the direct chat and the guest
    /// joins it, then the flow runs.
    static func run(_ initiator: DirectChatInitiator, guest seed: GuestSeed, member memberSeed: MemberSeed, on mac: LifecycleMac) async throws
        -> DirectChatRound
    {
        let ran = try await mac.incarnation { life -> DirectChatRound in
            let guestApp = try await life.launch(.app)
            let memberApp = try await life.launch(.app, on: memberSeed.mac)
            let processes = [guestApp, memberApp]
            try await guestApp.settle(owning: seed.key)
            try await memberApp.settle(owning: memberSeed.key)
            let guest = OwnedAccount(process: guestApp, key: seed.key, model: seed.model)
            let member = OwnedAccount(process: memberApp, key: memberSeed.key, model: memberSeed.model)
            let hosty = try InProcessPeer(connection: mac.server, account: try mac.model.registerUser("hosty"))
            try await hosty.uploadKeys()
            let group = try await hosty.createRoom(inviting: [guest.user, member.user], encrypted: true)
            try await settle(processes)
            try await guest.join(group)
            try await member.join(group)
            try await settle(processes)
            let direct = try await openDirectChat(between: guest, and: member, settling: processes)
            let start = mac.server.exchanges.count
            let end =
                switch initiator {
                case .guest: try await SasRun(processes: processes).verify(guest, with: member, target: .user(member.user))
                case .member: try await SasRun(processes: processes).verify(member, with: guest, target: .user(guest.user))
                }
            let requests = guest.requests(on: mac.server, from: start)
            let pin = try await guest.pin(of: member.user)
            try await guestApp.quit()
            try await memberApp.quit()
            return DirectChatRound(
                direct: direct, end: end,
                guestMethods: initiator == .member ? end.responderMethods : end.initiatorMethods, guestPinOfMember: pin,
                signingUploads: GuestTokenRequests.signingUploads(in: requests), groupSends: GuestTokenRequests.sends(in: requests, into: group),
                unlisted: try GuestTokenRequests.unlisted(requests, advertising: advertised), refused: mac.model.guestRequestsRefused,
                ledgerViolations: mac.ledger.violations)
        }
        return try ran.outcome.get()
    }

    /// The member opens a direct chat with the guest (`sync.openDM`), the guest joins it from its invite, and both stores
    /// list it as their joined direct chat with the other; returns the room.
    private static func openDirectChat(between guest: OwnedAccount, and member: OwnedAccount, settling processes: [LifecycleProcess]) async throws
        -> RoomId
    {
        try await member.submit(OpenDMCommand(user: guest.user), lane: .independent)
        try await settle(processes)
        guard let invited = try await member.directChat(with: guest.user, presence: .joinedOrInvited) else {
            throw DirectChatFailure.noDirectChat(invited: nil, guest: nil, member: nil)
        }
        try await guest.join(invited)
        try await settle(processes)
        let guestChat = try await guest.directChat(with: member.user, presence: .joined)
        let memberChat = try await member.directChat(with: guest.user, presence: .joined)
        guard guestChat == invited, memberChat == invited else {
            throw DirectChatFailure.noDirectChat(invited: invited, guest: guestChat, member: memberChat)
        }
        return invited
    }
}

/// Why the direct chat could not be set up.
enum DirectChatFailure: Error, Equatable {
    /// The guest and the member hold no direct chat with each other: the member's invited one, and each side's joined
    /// one, as far as each was found.
    case noDirectChat(invited: RoomId?, guest: RoomId?, member: RoomId?)
}
