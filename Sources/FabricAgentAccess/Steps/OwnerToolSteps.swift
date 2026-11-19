internal import FabricCore
internal import FabricRuntime
internal import FabricStore
internal import FabricSync

/// The `joining` step (agent access 4.2, 4.7, 15.10, 15.11): with the grant's "Ask before joining conversations" on, a
/// join of a conversation the user has not joined, the acceptance of an invitation among them, waits for the user's
/// Allow in Fabric's step sheet: "{client} wants to join a conversation for you.", the labelled rows Conversation and,
/// for a pending invitation, Invited by, the prepared command shown (a join that carries a message shows the message),
/// confirm Allow. Nothing reaches the server before Allow, and Don't Allow ends the operation `cancelled`.
enum JoiningStep {
    /// The step for a join of `room`, naming `invitedBy` when a pending invitation names its sender.
    static func step(room: RoomId, invitedBy: UserId?) throws(ToolError) -> FabricStep {
        var rows = [StepRow(label: .conversation, value: .room(room))]
        if let invitedBy {
            rows.append(StepRow(label: .invitedBy, value: .user(invitedBy)))
        }
        do {
            return try FabricStep(
                kind: try StepKindName("joining"), template: try StepTemplate("{client} wants to join a conversation for you."), slots: [.client], rows: rows,
                preparedCommand: .shown, confirm: .allow, confirmStyle: .standard)
        } catch {
            throw .internalFault(FaultReference.logged("the joining step's fixed parts did not build"))
        }
    }

    /// The step for a join by an address no room the store holds publishes: the address as the program gave it, and
    /// the sentence that Fabric has not looked it up, so the sheet shows what Fabric knows and no more (no name, no
    /// picture; the review of programs and links, 2026-11-17, row 6).
    static func step(address: RoomAlias) throws(ToolError) -> FabricStep {
        do {
            return try FabricStep(
                kind: try StepKindName("joining"),
                template: try StepTemplate("{client} wants to join a conversation by its address. Fabric has not looked the address up yet."),
                slots: [.client], rows: [StepRow(label: .conversation, value: .data(address.rawValue))], preparedCommand: .shown, confirm: .allow,
                confirmStyle: .standard)
        } catch {
            throw .internalFault(FaultReference.logged("the joining step's fixed parts did not build"))
        }
    }

    /// Whether the grant's resolver shows a pending invitation of the account to `room`, which a join of it answers.
    static func isInvited(to room: RoomId, account: AccountReads) async throws(ToolError) -> Bool {
        do {
            _ = try await account.visibleRoom(.room(room), in: [.invited])
            return true
        } catch {
            guard case .conversationNotFound = error else {
                throw error
            }
            return false
        }
    }

    /// Who invited the account to `room`, when the grant's resolver shows a pending invitation whose stripped state names
    /// its sender; `nil` for a room the account is not invited to, one the grant hides, or an unnamed sender.
    static func inviter(of room: RoomId, account: AccountReads) async throws(ToolError) -> UserId? {
        let visible: VisibleRoom
        do {
            visible = try await account.visibleRoom(.room(room), in: [.invited])
        } catch {
            guard case .conversationNotFound = error else {
                throw error
            }
            return nil
        }
        let facts = try await account.room(RoomFactsRepository.self, in: visible)
        let membership: Knowledge<OwnMembershipFact>
        do throws(StoreFailure) {
            membership = try await facts.ownMembership()
        } catch {
            throw ToolError(store: error)
        }
        guard case .known(.invited(inviter: .named(let inviter))) = membership else {
            return nil
        }
        return inviter
    }
}

/// The `first_contact` step (agent access 4.2, 4.7, 15.8): with the grant's "Ask before messaging someone new" on, a
/// `message_person` that would create a chat waits for the user's Allow in Fabric's step sheet: "{client} wants to start
/// a conversation with this person. Fabric has not looked them up yet.", the person's ID as the program gave it in a
/// labelled row (the review of programs and links, 2026-11-17, row 7: nothing is looked up before the Allow) and the
/// prepared command shown, so the sheet shows the first message before the user allows it; confirm Allow. Nothing
/// reaches the server before Allow, and Don't Allow ends the operation `cancelled`.
enum FirstContactStep {
    /// The step for a chat with `person`.
    static func step(person: UserId) throws(ToolError) -> FabricStep {
        do {
            return try FabricStep(
                kind: try StepKindName("first_contact"), template: try StepTemplate("{client} wants to start a conversation with this person. Fabric has not looked them up yet."), slots: [.client],
                rows: [StepRow(label: .person, value: .user(person))], preparedCommand: .shown, confirm: .allow, confirmStyle: .standard)
        } catch {
            throw .internalFault(FaultReference.logged("the first-contact step's fixed parts did not build"))
        }
    }
}

/// The `decline_invitation` step (agent access 4.2, 4.7, 15.11): with the grant's "Ask before answering invitations"
/// on, a `respond_to_invite` that declines waits for the user's Allow in Fabric's step sheet: "{client} wants to decline
/// an invitation for you.", the labelled rows Conversation and, when the invitation names its sender, Invited by, the
/// prepared command shown; confirm Allow. Nothing reaches the server before Allow, and Don't Allow ends the operation
/// `cancelled`.
enum DeclineInvitationStep {
    /// The step for declining the invitation to `room`, naming `invitedBy` when known.
    static func step(room: RoomId, invitedBy: UserId?) throws(ToolError) -> FabricStep {
        var rows = [StepRow(label: .conversation, value: .room(room))]
        if let invitedBy {
            rows.append(StepRow(label: .invitedBy, value: .user(invitedBy)))
        }
        do {
            return try FabricStep(
                kind: try StepKindName("decline_invitation"), template: try StepTemplate("{client} wants to decline an invitation for you."), slots: [.client],
                rows: rows, preparedCommand: .shown, confirm: .allow, confirmStyle: .standard)
        } catch {
            throw .internalFault(FaultReference.logged("the decline-invitation step's fixed parts did not build"))
        }
    }
}

/// The `rename_conversation` step (agent access 4.2, 4.7, 15.14): with the grant's "Ask before renaming conversations"
/// on, a rename waits for the user's Allow in Fabric's step sheet: "{client} wants to rename a conversation.", the
/// conversation in a labelled row and the prepared command shown, so the sheet shows the new name; confirm Allow.
/// Nothing reaches the server before Allow, and Don't Allow ends the operation `cancelled`.
enum RenameStep {
    /// The step for renaming `room`.
    static func step(room: RoomId) throws(ToolError) -> FabricStep {
        do {
            return try FabricStep(
                kind: try StepKindName("rename_conversation"), template: try StepTemplate("{client} wants to rename a conversation."), slots: [.client],
                rows: [StepRow(label: .conversation, value: .room(room))], preparedCommand: .shown, confirm: .allow, confirmStyle: .standard)
        } catch {
            throw .internalFault(FaultReference.logged("the rename step's fixed parts did not build"))
        }
    }
}

/// The `display_name` step (agent access 4.2, 4.7): with the grant's "Ask before changing your display name" on, a
/// `set_display_name` waits for the user's Allow in Fabric's step sheet: "{client} wants to change your display name on
/// {account}.", the prepared command shown, so the sheet shows the new name; confirm Allow. Nothing reaches the server
/// before Allow, and Don't Allow ends the operation `cancelled`.
enum DisplayNameStep {
    /// The step for the account's display name.
    static func step() throws(ToolError) -> FabricStep {
        do {
            return try FabricStep(
                kind: try StepKindName("display_name"), template: try StepTemplate("{client} wants to change your display name on {account}."),
                slots: [.client, .account], rows: [], preparedCommand: .shown, confirm: .allow, confirmStyle: .standard)
        } catch {
            throw .internalFault(FaultReference.logged("the display-name step's fixed parts did not build"))
        }
    }
}
