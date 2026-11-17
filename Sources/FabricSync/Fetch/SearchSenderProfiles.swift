internal import FabricAPI
internal import FabricCore
internal import FabricJSON
internal import FabricStore

/// The display knowledge a server search page brings about its senders (owner report R14: a person known only from
/// history showed as their Matrix ID on their search results). A search answer carries no member events, so the
/// request asks for each context's `profile_info` (`include_profile`; Synapse gives it, tuwunel leaves it empty), and a
/// sender still unnamed after it is asked for by their member event (`AccountServerSearch`). Both land in
/// `member_profile_seen`, which the shared reader names people by (`RoomSummaryRead.memberName`), never in the room's
/// current members.
enum SearchSenderProfiles {
    /// Keeps `profiles`, given as of the search result `event` of `room`, for the people the room's current members do
    /// not hold: as their member content of that moment, tied to the result, so a newer member event of theirs is never
    /// replaced by it and a newer result's profile replaces it (`MemberProfileUpsert`).
    static func record(_ profiles: [SearchProfile], at event: EventId, room: RoomId, in txn: inout WriteTransaction) throws(StoreFailure) {
        guard !profiles.isEmpty, case .interned(let reference) = try txn.lookup(event) else {
            return
        }
        let roomNid = try txn.intern(room)
        for profile in profiles {
            let userNid = try txn.intern(profile.user)
            guard try txn.query(MemberStandingQuery.membership, Parameters(roomNid, userNid)).isEmpty else {
                continue
            }
            try txn.execute(
                MemberProfileUpsert.seen, Parameters(roomNid, userNid, profile.content.encoded(), reference.nid),
                effect: .changes([.membership: [.room(room), .user(profile.user)]]))
        }
    }

    /// Keeps `answer`, a result's sender's member event as the server holds it now, as display knowledge: its content
    /// with no event, as a sender's lookup keeps a content-only answer (`ContentOnlyProfile`); a person the room's
    /// current members hold keeps the room's name.
    static func recordCurrent(_ answer: ServerSearchSenderAnswer, in txn: inout WriteTransaction) throws(StoreFailure) {
        guard let root = try? RawJSON(bytes: answer.value.encoded()).document().root else {
            return
        }
        let content = root["event_id"] != nil ? root["content"] : root
        guard let content else {
            return
        }
        let bytes = content.raw.bytes
        let roomNid = try txn.intern(answer.sender.room)
        let userNid = try txn.intern(answer.sender.user)
        guard try txn.query(MemberStandingQuery.membership, Parameters(roomNid, userNid)).isEmpty else {
            return
        }
        try txn.execute(
            ContentOnlyProfile.upsert, Parameters(roomNid, userNid, bytes),
            effect: .changes([.membership: [.room(answer.sender.room), .user(answer.sender.user)]]))
    }

    /// Whether this Mac knows how to show `sender` in their room: the room's members hold them (their member event now,
    /// with or without a name: asking the server would tell nothing more), or a member event stored for display names
    /// them.
    static func names(_ sender: ServerSearchSender, in txn: borrowing WriteTransaction) throws(StoreFailure) -> Bool {
        guard case .interned(let roomNid) = try txn.lookup(sender.room), case .interned(let userNid) = try txn.lookup(sender.user) else {
            return false
        }
        if try !txn.query(MemberStandingQuery.membership, Parameters(roomNid, userNid)).isEmpty {
            return true
        }
        switch try RoomSummaryRead.memberName(of: sender.user, nid: userNid, in: roomNid, store: txn) {
        case .named(let name): return name != UserText(sender.user.rawValue)
        case .notNamed: return false
        }
    }
}

/// The profile `profile_info` gives one sender of a search result.
struct SearchProfile: Sendable {
    /// The sender.
    let user: UserId
    /// Their display name then.
    let name: String?
    /// Their picture then.
    let avatar: String?

    /// The member content of the profile: a join (they spoke in the room then) with its name and picture.
    var content: JSONValue {
        var members: [JSONObject.Member] = [JSONObject.Member(key: "membership", value: .string("join"))]
        if let name {
            members.append(JSONObject.Member(key: "displayname", value: .string(name)))
        }
        if let avatar {
            members.append(JSONObject.Member(key: "avatar_url", value: .string(avatar)))
        }
        return .object(JSONObject(members: members))
    }
}
