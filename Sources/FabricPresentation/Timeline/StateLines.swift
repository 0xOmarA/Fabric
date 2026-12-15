internal import FabricCore
internal import FabricJSON
internal import FabricProtocol
internal import FabricSync

/// The parts of a stored state envelope the state lines read: its `state_key` and `unsigned.prev_content`, parsed once.
nonisolated struct StateEnvelope {
    /// The parsed envelope, absent when the stored bytes do not parse.
    private let root: JSONView?

    /// The envelope of the stored bytes `raw`.
    init(_ raw: [UInt8]) {
        root = (try? JSONDocument.parse(raw))?.root
    }

    /// The `state_key`, when the envelope has a string one.
    var stateKey: String? {
        guard let key = root?["state_key"] else {
            return nil
        }
        return try? key.string()
    }

    /// The `unsigned.prev_content` object the server sent, when it sent one (the client must be allowed to see the
    /// previous event, `client_event_without_room_id.yaml`).
    var previousContent: JSONView? {
        guard let previous = root?["unsigned"]?["prev_content"], previous.kind == .object else {
            return nil
        }
        return previous
    }

    /// The `content` object.
    var content: JSONView? {
        guard let content = root?["content"], content.kind == .object else {
            return nil
        }
        return content
    }
}

/// The `m.room.member` transition table (`m.room.member.yaml`; DESIGN C11): which line, if any, a membership event
/// shows.
///
/// The previous membership is `unsigned.prev_content`'s, and `leave` when the server sent none or its membership does
/// not read, as the schema requires ("If not present, the user's previous membership must be assumed as leave");
/// Fabric never substitutes the event `unsigned.replaces_state` names. The "No change" and "Must never happen" cells
/// have no line.
nonisolated enum MembershipTable {
    /// The change `member` states, or `nil` for a cell with no line.
    static func change(_ member: MemberContent, event: SourceEvent) -> MembershipChange? {
        let envelope = StateEnvelope(event.raw)
        let subject: UserId
        let lookedUp: MemberNameLookup
        switch event.memberSubject {
        case .member(let user, let name):
            subject = user
            lookedUp = name
        case .notMembership:
            subject = event.sender
            lookedUp = event.senderName
        }
        let previous = envelope.previousContent
        let previousMembership = previous.flatMap { try? $0.decode(MembershipState.self, at: "membership") } ?? .leave
        let bySubject = subject == event.sender
        guard let kind = kind(member, previous: previousMembership, previousContent: previous, bySubject: bySubject) else {
            return nil
        }
        var change = MembershipChange(
            subject: subject, subjectName: name(member, of: subject, previous: previous, lookedUp: lookedUp), kind: kind,
            reason: member.reason.flatMap { $0.isEmpty ? nil : UserText($0) })
        change.directInvitation = member.membership == .invite && member.isDirect == true
        return change
    }

    /// The kind of the cell (`previous` → `member.membership`), `nil` for a cell with no line.
    private static func kind(_ member: MemberContent, previous: MembershipState, previousContent: JSONView?, bySubject: Bool)
        -> MembershipChangeKind?
    {
        switch (previous, member.membership) {
        case (_, .unknown): return .other
        case (.leave, .invite), (.unknown, .invite):
            return member.thirdPartyInvite.map { .thirdPartyInviteBound(UserText($0.displayName)) } ?? .invited
        case (.knock, .invite): return .knockAccepted
        case (.invite, .invite), (.join, .invite), (.ban, .invite): return nil
        case (.leave, .join), (.unknown, .join), (.invite, .join): return .joined
        case (.join, .join): return profileChange(member, previous: previousContent).map(MembershipChangeKind.profileChanged)
        case (.ban, .join), (.knock, .join): return nil
        case (.invite, .leave): return bySubject ? .declinedInvite : .inviteWithdrawn
        case (.join, .leave): return bySubject ? .left : .kicked
        case (.ban, .leave): return .unbanned
        case (.knock, .leave): return bySubject ? .knockWithdrawn : .knockDeclined
        case (.leave, .leave), (.unknown, .leave): return nil
        case (.join, .ban): return .kickedAndBanned
        case (.leave, .ban), (.unknown, .ban), (.invite, .ban), (.knock, .ban): return .banned
        case (.ban, .ban): return nil
        case (.leave, .knock), (.unknown, .knock): return .knocked
        case (.invite, .knock): return .knockedAgain
        case (.join, .knock), (.ban, .knock), (.knock, .knock): return nil
        }
    }

    /// What a join → join changed; `nil` when neither the display name nor the avatar did, which says nothing.
    private static func profileChange(_ member: MemberContent, previous: JSONView?) -> ProfileChange? {
        let previousName = previous.flatMap { try? $0.decode(String.self, at: "displayname") }.flatMap { $0.isEmpty ? nil : $0 }
        let previousAvatar = previous.flatMap { try? $0.decode(String.self, at: "avatar_url") }.flatMap { $0.isEmpty ? nil : $0 }
        let currentName = member.displayName.flatMap { $0.isEmpty ? nil : $0 }
        let currentAvatar = member.avatarUrl.map(\.rawValue).flatMap { $0.isEmpty ? nil : $0 }
        let name: ProfileNameChange =
            switch (previousName, currentName) {
            case (let old, .some(let new)) where old != new: .set(UserText(new), previous: old.map(UserText.init))
            case (.some(let old), .none): .removed(previous: UserText(old))
            case (.some, .some), (.none, .some), (.none, .none): .unchanged
            }
        let avatar: ProfileAvatarChange =
            switch (previousAvatar, currentAvatar) {
            case (let old, .some(let new)) where old != new: .changed
            case (.some, .none): .removed
            case (.some, .some), (.none, .some), (.none, .none): .unchanged
            }
        guard name != .unchanged || avatar != .unchanged else {
            return nil
        }
        return ProfileChange(name: name, avatar: avatar)
    }

    /// The member's name as the room names them now, the name their message rows show (Slack names a person the same
    /// way on every row, `messages/034`): the room's name for the member, else the event's `displayname`, else its
    /// previous content's (a leave or ban usually carries none). A member who joined as "ben" and then set "Ben Ortiz"
    /// joined as Ben Ortiz. The room's name counts only when it is a display name: a member whose current member event
    /// has none (everyone who left, was removed or was banned) is named by their bare user ID (`MemberDisplay`), and
    /// their lines keep the name the events carry.
    private static func name(_ member: MemberContent, of subject: UserId, previous: JSONView?, lookedUp: MemberNameLookup) -> UserText? {
        if case .named(let name) = lookedUp, name != UserText(subject.rawValue) {
            return name
        }
        if let name = member.displayName, !name.isEmpty {
            return UserText(name)
        }
        if let name = previous.flatMap({ try? $0.decode(String.self, at: "displayname") }), !name.isEmpty {
            return UserText(name)
        }
        return nil
    }
}

/// The difference an `m.room.server_acl` event makes against its previous content (`server_acls.md` 34 to 35:
/// clients should describe changes to the server ACLs to the user).
nonisolated enum ServerACLDiff {
    /// The change `acl` makes, read against the envelope's `unsigned.prev_content`.
    static func change(to acl: ServerACLContent, envelope raw: [UInt8]) -> ServerACLChange {
        let deny = unique(acl.deny ?? [])
        let allow = unique(acl.allow ?? [])
        let literals = acl.allowIPLiterals ?? true
        guard let previous = StateEnvelope(raw).previousContent.flatMap({ try? ServerACLContent(json: $0) }) else {
            return ServerACLChange(
                baseline: .noPreviousRules, notAllowed: deny.map(UserText.init), allowedAgain: [], ipLiterals: literals ? .unchanged : .notAllowed)
        }
        let previousDeny = unique(previous.deny ?? [])
        let previousAllow = unique(previous.allow ?? [])
        let previousLiterals = previous.allowIPLiterals ?? true
        let notAllowed = unique(deny.filter { !previousDeny.contains($0) } + previousAllow.filter { !allow.contains($0) })
        let allowedAgain = unique(previousDeny.filter { !deny.contains($0) } + allow.filter { !previousAllow.contains($0) })
        let ipLiterals: IPLiteralChange =
            switch (previousLiterals, literals) {
            case (true, false): .notAllowed
            case (false, true): .allowed
            case (true, true), (false, false): .unchanged
            }
        return ServerACLChange(
            baseline: .previousRules, notAllowed: notAllowed.map(UserText.init), allowedAgain: allowedAgain.map(UserText.init), ipLiterals: ipLiterals)
    }

    /// `names` in order without repeats.
    private static func unique(_ names: [String]) -> [String] {
        names.reduce(into: [String]()) { kept, name in
            if !kept.contains(name) {
                kept.append(name)
            }
        }
    }
}

/// State whose lines read the content leniently, because a wiped or partial content is itself the change.
nonisolated enum LenientState {
    /// The change of a state event of `type` read from its stored envelope, or `nil` when the strict path decides.
    ///
    /// - `m.room.policy` whose content is wiped or lacks a required field: the room uses no policy server
    ///   (`policy_servers.md` 19 to 21, 77 to 79), so the line is the removal.
    /// - `m.room.third_party_invite` (`third_party_invites.md`): with a `display_name` it is the invitation, by that name
    ///   and never by its address; without one (revoked, its content emptied) it is the revocation, named from the
    ///   previous content when the server sent it.
    static func change(of type: EventType, envelope raw: [UInt8]) -> StateChange? {
        switch type.rawValue {
        case "m.room.policy":
            let envelope = StateEnvelope(raw)
            guard let content = envelope.content, case .valid = EventContent.decode(type: type, from: content) else {
                return .policyServer(nil)
            }
            return nil
        case "m.room.third_party_invite":
            let envelope = StateEnvelope(raw)
            if let name = displayName(in: envelope.content) {
                return .thirdPartyInvite(UserText(name))
            }
            return .thirdPartyInviteRevoked(displayName(in: envelope.previousContent).map(UserText.init))
        default:
            return nil
        }
    }

    /// The non-empty `display_name` string of a third-party invitation's content.
    private static func displayName(in content: JSONView?) -> String? {
        guard let name = content.flatMap({ try? $0.decode(String.self, at: "display_name") }), !name.isEmpty else {
            return nil
        }
        return name
    }
}
