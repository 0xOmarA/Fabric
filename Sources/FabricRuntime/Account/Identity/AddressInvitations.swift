package import FabricAPI
package import FabricCore
package import FabricSync
package import FabricWork
internal import FabricStore
internal import os

/// Inviting people by email address or phone number (third_party_invites.md; identity-service-api.md "Security
/// considerations"; EI 1.37, DC 12.1), for a room the user is in and for a room being created.
///
/// Each address is looked up first at the account's identity server: an address bound to a Matrix user invites that
/// user (`sync.membership` invite on the room's lane, or the creation's `invite`), and only an unbound one becomes a
/// third-party invitation (`sync.roomAdmin` `inviteByThirdParty`, or the creation's `invite_3pid`), whose identity token
/// is attached when its request is made and never stored. The identity server stores invitations for email addresses
/// only (`/store-invite`), so an unbound phone number cannot be invited and says so. Nothing is sent while the identity
/// session refuses (no server chosen, none wanted, terms the user must accept, a clear-text-only server the user did not
/// agree to): the call ends with that reason for the sheet.
///
/// ```swift
/// let results = try await AddressInvitations(lookup: IdentityLookup(session: runtime.identity), commands: submitter)
///     .invite([alice], to: room, interaction: .user(sheet), trace: .random())
/// ```
package struct AddressInvitations: Sendable {
    /// The lookups.
    private let lookup: IdentityLookup
    /// Where the invitations are recorded.
    private let commands: any CommandSubmitter

    /// Invitations looked up through `lookup` and recorded through `commands`.
    package init(lookup: IdentityLookup, commands: any CommandSubmitter) {
        self.lookup = lookup
        self.commands = commands
    }

    /// Invites the people behind `addresses` to `room`, one result per address in order.
    package func invite(_ addresses: [ThreePidAddress], to room: RoomId, interaction: IdentityInteraction, trace: TraceID)
        async throws(IdentityLookupFailure) -> [AddressInvitation]
    {
        let found = try await lookup.lookUp(addresses, interaction: interaction, trace: trace)
        var results: [AddressInvitation] = []
        for address in addresses {
            results.append(AddressInvitation(address: address, outcome: await invite(address, to: room, found: found)))
        }
        return results
    }

    /// Records the creation of a room from `request`, placed at `place`, that invites the people behind `addresses`
    /// too: the bound ones join the request's `invite`, the unbound email addresses go to the identity server as
    /// `invite_3pid`; one result per address in order, and the creation's receipt when it was recorded.
    package func createRoom(
        _ request: CreateRoomRequest, place: CreationPlace = .standalone, inviting addresses: [ThreePidAddress], interaction: IdentityInteraction,
        trace: TraceID
    ) async throws(IdentityLookupFailure) -> AddressRoomCreation {
        let found = try await lookup.lookUp(addresses, interaction: interaction, trace: trace)
        var invited = request.invite ?? []
        var thirdParty: [ThirdPartyInvitee] = []
        var plans: [CreationInvitation] = []
        for address in addresses {
            if let user = found.user(for: address) {
                if !invited.contains(user) {
                    invited.append(user)
                }
                plans.append(CreationInvitation(address: address, plan: .user(user)))
            } else if address.medium == .email {
                thirdParty.append(ThirdPartyInvitee(identityServer: found.server, address: address))
                plans.append(CreationInvitation(address: address, plan: .byAddress))
            } else {
                plans.append(CreationInvitation(address: address, plan: .notInvitable(.phoneNumberWithoutAccount)))
            }
        }
        let full = CreateRoomRequest(
            visibility: request.visibility, roomAliasName: request.roomAliasName, name: request.name, topic: request.topic,
            invite: invited.isEmpty ? nil : invited, invite3pid: nil, roomVersion: request.roomVersion, creationContent: request.creationContent,
            initialState: request.initialState, preset: request.preset, isDirect: request.isDirect,
            powerLevelContentOverride: request.powerLevelContentOverride, extensions: request.extensions)
        let recorded: CreationRecording
        do {
            recorded = .recorded(try await commands.submit(try Self.command(CreateRoomCommand(request: full, thirdParty: thirdParty, place: place), lane: .independent)))
        } catch {
            Log.intents.error("a room creation with addresses could not be recorded: \(String(describing: error), privacy: .public)")
            recorded = .notRecorded(error)
        }
        return AddressRoomCreation(recorded: recorded, invitations: plans.map { $0.invitation(recorded) })
    }

    /// The invitation of one looked-up address.
    private func invite(_ address: ThreePidAddress, to room: RoomId, found: IdentityLookupResult) async -> AddressInvitationOutcome {
        do throws(CommandSubmitFailure) {
            if let user = found.user(for: address) {
                let command = try Self.command(MembershipCommand(room: room, action: .invite(user)), lane: .serial(.room(room)))
                return .invitingUser(user, try await commands.submit(command))
            } else if address.medium == .email {
                let command = try Self.command(
                    RoomAdminCommand(.inviteByThirdParty(room, ThirdPartyInvitee(identityServer: found.server, address: address))), lane: .independent)
                return .invitingByAddress(try await commands.submit(command))
            } else {
                return .notInvitable(.phoneNumberWithoutAccount)
            }
        } catch {
            Log.intents.error("an invitation by address could not be recorded: \(String(describing: error), privacy: .public)")
            return .notRecorded(error)
        }
    }

    /// `payload` as a command of the interface on `lane`.
    private static func command<Payload: CommandPayload>(_ payload: Payload, lane: Lane) throws(CommandSubmitFailure) -> Command {
        do {
            return try Command(payload, lane: lane, origin: .ui)
        } catch {
            throw .storage(.constraint(ConstraintName(kind: .storeInvariant, detail: "\(Payload.kind) declares invalid payload versions")))
        }
    }
}

/// What happened to one address of an invitation.
package struct AddressInvitation: Sendable, Equatable {
    /// The address.
    package let address: ThreePidAddress
    /// What was recorded for it.
    package let outcome: AddressInvitationOutcome

    /// The outcome of `address`.
    package init(address: ThreePidAddress, outcome: AddressInvitationOutcome) {
        self.address = address
        self.outcome = outcome
    }
}

/// What an address's invitation became. The receipt is the recorded command's, which the sheet follows to the server's
/// answer (`IntentFollower`): a refusal of the identity session ends it with `IdentityRefusal`'s code; in a room
/// creation it is the creation's command, which carries every invitation.
package enum AddressInvitationOutcome: Sendable, Equatable {
    /// The address is bound to this user, who is invited as a Matrix user by the command of `receipt`.
    case invitingUser(UserId, CommandReceipt)
    /// The address is bound to nobody: the identity server is asked to store the invitation and mail it, by the
    /// command of `receipt`.
    case invitingByAddress(CommandReceipt)
    /// The address cannot be invited.
    case notInvitable(NotInvitableReason)
    /// The invitation could not be recorded.
    case notRecorded(CommandSubmitFailure)
}

/// Why an address cannot be invited.
package enum NotInvitableReason: Sendable, Equatable {
    /// A phone number bound to no account: identity servers store invitations for email addresses only.
    case phoneNumberWithoutAccount
}

/// What a room creation with addresses recorded.
package struct AddressRoomCreation: Sendable, Equatable {
    /// Whether the creation was recorded.
    package let recorded: CreationRecording
    /// One result per address, in order.
    package let invitations: [AddressInvitation]
}

/// What a room creation does with one address, before its command is recorded.
private struct CreationInvitation {
    /// The address.
    let address: ThreePidAddress
    /// What the creation does with it.
    let plan: CreationInvitationPlan

    /// The address's outcome once the creation is `recorded`, or not.
    func invitation(_ recorded: CreationRecording) -> AddressInvitation {
        switch (plan, recorded) {
        case (.notInvitable(let reason), _): AddressInvitation(address: address, outcome: .notInvitable(reason))
        case (_, .notRecorded(let failure)): AddressInvitation(address: address, outcome: .notRecorded(failure))
        case (.user(let user), .recorded(let receipt)): AddressInvitation(address: address, outcome: .invitingUser(user, receipt))
        case (.byAddress, .recorded(let receipt)): AddressInvitation(address: address, outcome: .invitingByAddress(receipt))
        }
    }
}

/// How a room creation invites one address.
private enum CreationInvitationPlan {
    /// As this Matrix user, in the request's `invite`.
    case user(UserId)
    /// By address, in the request's `invite_3pid`.
    case byAddress
    /// Not at all.
    case notInvitable(NotInvitableReason)
}

/// Whether a room creation's command was recorded.
package enum CreationRecording: Sendable, Equatable {
    /// Recorded with this receipt; its intent's outcome follows.
    case recorded(CommandReceipt)
    /// Not recorded.
    case notRecorded(CommandSubmitFailure)
}
