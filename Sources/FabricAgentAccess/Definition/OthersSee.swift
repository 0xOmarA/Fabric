internal import FabricAccount
internal import FabricAPI
internal import FabricCore
internal import FabricSync
internal import FabricWork

/// What other people can see of a command a tool prepares (agent access 5.3, owner's rule "a program asks before it
/// does what other people see"). Each tool declares the effects its commands may have (`AccessTool.othersSee`); the
/// published description ends with one sentence per declared effect (`OthersSee.sentence`), and the pipeline refuses,
/// as `internal_fault` with nothing stored or submitted, a prepared command whose effects the tool does not declare
/// (`CallPipeline.command`), so a description cannot say less than the code does.
package enum VisibleEffect: String, Sendable, Hashable, CaseIterable, Comparable {
    /// A message goes into a conversation.
    case sendsMessage = "sends_message"
    /// A new conversation is created on the server.
    case createsConversation = "creates_conversation"
    /// A person is invited.
    case invitesPerson = "invites_person"
    /// The user joins a conversation they were not invited to.
    case joinsConversation = "joins_conversation"
    /// The user accepts an invitation, joining its conversation.
    case acceptsInvitation = "accepts_invitation"
    /// The user declines an invitation.
    case declinesInvitation = "declines_invitation"
    /// The user leaves a conversation, asks to join one, or changes another member's membership.
    case changesMembership = "changes_membership"
    /// A conversation's name changes.
    case renamesConversation = "renames_conversation"
    /// Another of a conversation's settings changes.
    case changesConversationSettings = "changes_conversation_settings"
    /// The user's display name changes.
    case changesDisplayName = "changes_display_name"
    /// Another part of the user's profile changes.
    case changesProfile = "changes_profile"

    /// The sentence the description carries for this effect: what other people see, in the model's words.
    package var sentence: String {
        switch self {
        case .sendsMessage: "The people in the conversation see the message."
        case .createsConversation: "A new conversation is created on the server."
        case .invitesPerson: "The person gets an invitation to it."
        case .joinsConversation: "The people in the conversation see the user join."
        case .acceptsInvitation: "Accepting an invitation joins its conversation, and its people see the user join."
        case .declinesInvitation: "The person who sent the invitation can see it was declined."
        case .changesMembership: "The people in the conversation see the membership change."
        case .renamesConversation: "Everyone in the conversation sees the new name."
        case .changesConversationSettings: "Everyone in the conversation sees the change."
        case .changesDisplayName: "Everyone in every conversation the user is in sees the new name."
        case .changesProfile: "Other people see the user's new profile."
        }
    }

    /// Declaration order.
    package static func < (lhs: VisibleEffect, rhs: VisibleEffect) -> Bool {
        let order = allCases
        return (order.firstIndex(of: lhs) ?? 0) < (order.firstIndex(of: rhs) ?? 0)
    }
}

/// The sentences a tool's description ends with (agent access 5.3): what other people see, and, for a tool whose
/// actions the user is asked about first, that the operation waits for the user's approval.
package enum OthersSee {
    /// The sentence of a tool that changes nothing anyone else can see.
    package static let nothing = "Other people see nothing of this."

    /// The opening of the list of effects.
    package static let opening = "What other people see:"

    /// The sentence of a tool that may ask first.
    package static let asking =
        "Unless the user turned this off for this app, Fabric first asks the user in Fabric: the operation then waits with approval.state waiting_for_approval and nothing reaches anyone before the user allows it; a refusal ends it cancelled with refused_by_user, and if nobody answers by approval.expires_at (24 hours) nothing happens and it ends cancelled with approval_timed_out."

    /// The full description of a tool: its own text, then what other people see, then the asking sentence when `asks`.
    package static func description(_ text: String, effects: Set<VisibleEffect>, asks: Bool) -> String {
        var parts = [text]
        if effects.isEmpty {
            parts.append(nothing)
        } else {
            parts.append(([opening] + effects.sorted().map(\.sentence)).joined(separator: " "))
        }
        if asks {
            parts.append(asking)
        }
        return parts.joined(separator: " ")
    }

    /// The effects of `payload`, a prepared command's value, as other people would see them; `nil` for a kind this
    /// table does not list (a test fixture's), which the pipeline does not check.
    static func effects<Payload: RegisteredCommandPayload>(of payload: Payload) -> Set<VisibleEffect>? {
        switch payload {
        case is SendRoomEventCommand:
            return [.sendsMessage]
        case let open as OpenDMCommand:
            return open.firstMessage == nil ? [.createsConversation, .invitesPerson] : [.createsConversation, .invitesPerson, .sendsMessage]
        case let create as CreateRoomCommand:
            var effects: Set<VisibleEffect> = [.createsConversation]
            if !(create.request.invite ?? []).isEmpty || !create.thirdParty.isEmpty {
                effects.insert(.invitesPerson)
            }
            if create.firstMessage != nil {
                effects.insert(.sendsMessage)
            }
            return effects
        case is JoinAddressCommand:
            return [.joinsConversation]
        case let membership as MembershipCommand:
            var effects: Set<VisibleEffect> =
                switch membership.action {
                case .join: membership.answersInvitation ? [.acceptsInvitation] : [.joinsConversation]
                case .leave: membership.answersInvitation ? [.declinesInvitation] : [.changesMembership]
                case .invite: [.invitesPerson]
                case .kick, .ban, .unban, .knock, .forget: [.changesMembership]
                }
            if membership.firstMessage != nil {
                effects.insert(.sendsMessage)
            }
            return effects
        case let state as SetStateCommand:
            return state.eventType.rawValue == "m.room.name" ? [.renamesConversation] : [.changesConversationSettings]
        case let profile as AccountOperationCommand<ProfileEditOperation>:
            switch profile.operation {
            case .set(let field, _), .remove(let field):
                return field == ProfileEditSuccess.displayNameField ? [.changesDisplayName] : [.changesProfile]
            }
        default:
            switch payload.actionClass {
            case .is(.read), .cancellation: return []
            case .is, .bySender: return nil
            }
        }
    }
}
