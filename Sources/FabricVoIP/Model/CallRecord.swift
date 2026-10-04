package import FabricCore
package import FabricProtocol
package import FabricStore

/// One call as committed, for PN's ring decider and the call UI (ES 1.6.3; read inside transactions through
/// `CallStateReader`).
///
/// A record exists once the call's `m.call.invite` is stored, whatever reached the store first; settlements
/// stored earlier (a hangup that arrived before its invite through pagination) are already folded in. Whether
/// the invite rings is PN's decision over its ledger: this record never says "ring".
///
/// The design's `arrival` field is not here: `Arrival` is DC's type in FabricSync, a level above FabricVoIP, and
/// it is diagnostic only (PN classifies by its own placement evidence). PN reads `event.first_arrival` of
/// `invite` when it wants it.
package struct CallRecord: Sendable, Equatable {
    /// Room and call.
    package let call: CallKey
    /// The invite event.
    package let invite: EventId
    /// Incoming or outgoing for this account.
    package let direction: CallDirection
    /// Caller and the caller's party, when the invite named one.
    package let caller: CallParty
    /// Who the invite is for.
    package let invitee: InviteeScope
    /// Voice or video.
    package let media: CallMedia
    /// Declared lifetime.
    package let lifetime: Duration
    /// The invite's `origin_server_ts` (the sending server's clock; evidence only).
    package let originTimestamp: ServerInstant
    /// Clamped age at receipt (backbone 3.7), or `.unknown(.notReportedByServer)`; never zero by default.
    /// Evidence only: tuwunel computes it from the sending server's clock (backbone F21).
    package let ageAtReceipt: Knowledge<EventAge>
    /// The protocol generation of the invite's `version` (`0` is legacy; `"1"`, `1` and everything else current).
    package let protocolLevel: CallProtocolLevel
    /// Settlement so far.
    package let phase: CallRecordPhase
    /// Who answered, if anyone.
    package let answer: AnswerState
}

/// Whether this account has a call in progress (PN shows a silent call-waiting alert then).
package enum ActiveCallState: Sendable, Equatable {
    /// No answered, unsettled call younger than 4 hours of server age.
    case none
    /// A call in this room is answered and not hung up.
    case active(CallKey)
}

/// How a call stands, as the store's events settle it (`call.phase` with `hangup_reason`).
package enum CallRecordPhase: Sendable, Equatable {
    /// Invited; nothing settled it yet.
    case invited
    /// An answer was accepted (selected, or the first one when nothing was selected).
    case answered
    /// The callee rejected it before any answer.
    case rejected
    /// A party hung up, with the reason as sent (`user_hangup` when a version 0 hangup gave none).
    case hungUp(CallHangupReason)
    /// The other party left the room (spec: treated as a hangup).
    case otherPartyLeft
    /// The caller selected an answer from another user (this account's devices did not get the call).
    case otherAnswerSelected

    /// Whether anything settled the call; only an `invited` call can still ring.
    package var settlement: CallSettlement {
        switch self {
        case .invited: .open
        case .answered, .rejected, .hungUp, .otherPartyLeft, .otherAnswerSelected: .settled
        }
    }

    /// The persisted phase code.
    var code: CallRecordPhaseCode {
        switch self {
        case .invited: .invited
        case .answered: .answered
        case .rejected: .rejected
        case .hungUp: .hungUp
        case .otherPartyLeft: .otherPartyLeft
        case .otherAnswerSelected: .otherAnswerSelected
        }
    }

    /// The persisted hangup reason, present exactly for `hungUp`.
    var hangupReason: String? {
        switch self {
        case .hungUp(let reason): reason.wireValue
        case .invited, .answered, .rejected, .otherPartyLeft, .otherAnswerSelected: nil
        }
    }
}

/// Whether a call is still open.
package enum CallSettlement: Sendable, Equatable {
    /// Invited and not settled.
    case open
    /// Answered, rejected, hung up or left.
    case settled
}

/// Who answered a call.
package enum AnswerState: Sendable, Equatable {
    /// Nobody yet.
    case none
    /// Answered by this side, from this party (absent for a version 0 answer, which has no `party_id`).
    case answered(AnsweringSide, party: CallPartyID?)
}

/// Which user answered.
package enum AnsweringSide: Sendable, Equatable {
    /// The account's own user, from any of its devices.
    case ownUser
    /// Another user.
    case otherUser
}

/// Whether the account placed the call (`call.direction`).
package enum CallDirection: Int64, PersistedCode, CaseIterable {
    /// Another user sent the invite.
    case incoming = 1
    /// The own user sent the invite, from any device.
    case outgoing = 2
}

/// Who an invite is for, from this account's point of view (`call.invitee`).
package enum InviteeScope: Int64, PersistedCode, CaseIterable {
    /// No `invitee`: any member but the sender.
    case anyMember = 1
    /// The own user.
    case ownUser = 2
    /// Another user.
    case anotherUser = 3
}

/// Voice or video (`call.media`): video when the offer has a sending video section.
package enum CallMedia: Int64, PersistedCode, CaseIterable {
    /// Audio only.
    case voice = 1
    /// Audio and video.
    case video = 2
}

/// `call.phase` codes (ES 1.6.3).
enum CallRecordPhaseCode: Int64, PersistedCode, CaseIterable {
    /// Invited.
    case invited = 1
    /// Answered.
    case answered = 2
    /// Rejected.
    case rejected = 3
    /// Hung up.
    case hungUp = 4
    /// The other party left the room.
    case otherPartyLeft = 5
    /// Another answer was selected.
    case otherAnswerSelected = 6
}

/// `call.answer_origin` codes.
enum AnswerOriginCode: Int64, PersistedCode, CaseIterable {
    /// Nobody answered.
    case none = 1
    /// The own user answered.
    case ownUser = 2
    /// Another user answered.
    case otherUser = 3
}
