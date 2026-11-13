internal import FabricAPI
internal import FabricCore
internal import FabricRuntime
internal import FabricStore
internal import FabricSync
internal import FabricUI
internal import FabricWork
internal import os

/// Add People's email addresses (DESIGN 3.17.4; `third_party_invites.md`; `AddressInvitations`): each address is looked
/// up at the account's identity server with the hashed scheme, a bound address invites its Matrix user, and an unbound
/// one becomes an invitation by address, whose identity token is attached when the homeserver request is made; the
/// invitation is followed until the homeserver answered (`IntentFollower`). Add People offers email addresses only while
/// the account's identity server is chosen and its terms accepted (`IdentityServerSettings.emailInvitations`); a server
/// that asks for new terms meanwhile ends the invitation with that reason, sent nowhere, and Server Settings' Accept
/// Terms… takes them.
nonisolated struct AddressInviter: AddressInviting {
    /// The account's identity features.
    let identity: AccountIdentity
    /// Follows each invitation's intent.
    let follower: IntentFollower
    /// The account's user, whose store shows a Matrix user's invitation once the server took it.
    let user: UserId

    /// Invites the person behind `address` to `room`.
    func invite(email address: String, to room: RoomId) async -> InviteOutcome {
        guard let parsed = try? ThreePidAddress(email: address) else {
            return .notInvitedByEmail(.failed)
        }
        let invitations: AddressInvitations
        do throws(AccountIdentityUnavailable) {
            invitations = try await identity.invitations()
        } catch {
            return .notInvitedByEmail(.failed)
        }
        let results: [AddressInvitation]
        do throws(IdentityLookupFailure) {
            results = try await invitations.invite([parsed], to: room, interaction: .none, trace: TraceID.random())
        } catch {
            return .notInvitedByEmail(Self.refusal(of: error))
        }
        switch results.first?.outcome {
        case .invitingUser(let invitee, let receipt):
            return await follow(receipt, shownBy: MemberInvited(room: room, invitee: invitee, account: user), byEmail: false)
        case .invitingByAddress(let receipt):
            return await follow(receipt, shownBy: IntentStateOnly(), byEmail: true)
        case .notInvitable, .notRecorded, .none:
            return .notInvitedByEmail(.failed)
        }
    }

    /// Waits for the homeserver's answer to the command of `receipt`, `effect` showing it in the store: a Matrix user's
    /// invitation is a membership command, whose intent row goes once the server took it, so the member event shows
    /// it (as Add People's own invitations are followed); an invitation by address keeps its row.
    private func follow(_ receipt: CommandReceipt, shownBy effect: some CommandEffect, byEmail: Bool) async -> InviteOutcome {
        switch await follower.end(of: IntentID(receipt.id), shownBy: effect) {
        case .accepted:
            return byEmail ? .invitedByEmail : .invited
        case .failed(let failure):
            Log.ui.notice("an invitation by email was refused: \(cases: failure)")
            return byEmail ? .notInvitedByEmail(.refusedByServer) : .failed(failure)
        case .withdrawn, .stoppedWaiting:
            return .notInvitedByEmail(.failed)
        }
    }

    /// The reason a lookup's `failure` gives.
    static func refusal(of failure: IdentityLookupFailure) -> EmailInviteRefusal {
        switch failure {
        case .identity(.termsDeclined), .identity(.termsRequired): .termsNotAccepted
        case .identity(.disabled), .identity(.unanswered), .identity(.misconfigured), .identity(.notYetKnown): .identityServerOff
        case .identity, .unhashedNeedsConsent, .noSupportedAlgorithm: .failed
        }
    }
}
