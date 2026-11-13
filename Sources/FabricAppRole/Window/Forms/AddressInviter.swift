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
        case .invitingUser(_, let receipt):
            return await follow(receipt, byEmail: false)
        case .invitingByAddress(let receipt):
            return await follow(receipt, byEmail: true)
        case .notInvitable, .notRecorded, .none:
            return .notInvitedByEmail(.failed)
        }
    }

    /// Waits for the homeserver's answer to the command of `receipt`.
    private func follow(_ receipt: CommandReceipt, byEmail: Bool) async -> InviteOutcome {
        switch await follower.end(of: IntentID(receipt.id), shownBy: IntentStateOnly()) {
        case .accepted:
            return byEmail ? .invitedByEmail : .invited
        case .failed(let failure):
            Log.ui.notice("an invitation by email was refused: \(String(describing: failure), privacy: .public)")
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
