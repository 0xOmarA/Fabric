internal import FabricAPI
package import FabricCore
internal import FabricJSON
internal import FabricStore

/// The lookup of people a shown message mentions and the store knows nothing of (owner report R14: a mention of a
/// person the Mac had not loaded showed their address while every other pill showed a name). Each person is asked for
/// once per process and room: their member event (`GET /rooms/{roomId}/state/m.room.member/{userId}?format=event`),
/// else, when they are not in the room or their membership names nobody, their profile (`GET /profile/{userId}`). The
/// answer is display knowledge (`member_profile_seen`, with no event, as a sender's content-only lookup keeps one),
/// never the room's current members; the commit marks the person's membership, so the views that mention them read
/// again and their pills read the name in place.
extension EventLoader {
    /// The people one call asks for at most.
    static let mentionedLimit = 8

    /// Asks for each of `people` mentioned in `room` not asked for before, that the store still knows nothing of.
    package func resolveMentioned(_ people: [UserId], in room: RoomId, trace: TraceID) async {
        let fresh = people.map { ServerSearchSender(room: room, user: $0) }.filter { askedPeople.insert($0).inserted }.prefix(Self.mentionedLimit)
        guard !fresh.isEmpty else {
            return
        }
        let asked = Array(fresh)
        let unknown: [ServerSearchSender]
        do {
            unknown = try await readers.read { snapshot throws(StoreFailure) -> [ServerSearchSender] in
                var unknown: [ServerSearchSender] = []
                for sender in asked where try RoomSummaryRead.memberName(of: sender.user, in: sender.room, snapshot: snapshot) == .notNamed {
                    unknown.append(sender)
                }
                return unknown
            }.value
        } catch {
            return
        }
        var answers: [ServerSearchSenderAnswer] = []
        for sender in unknown {
            if let content = await mentionedProfile(of: sender, trace: trace) {
                answers.append(ServerSearchSenderAnswer(sender: sender, value: content))
            }
        }
        guard !answers.isEmpty else {
            return
        }
        let context = CommitContext(attention: .none, now: time.continuousNow, receivedAt: time.continuousNow)
        _ = try? await writer.write(.pagination(trace, .focus), context: context) { txn throws(StoreFailure) in
            for answer in answers {
                try SearchSenderProfiles.recordCurrent(answer, in: &txn)
            }
        }
    }

    /// The member content that names `sender`: their member event's, when it is a join or an invite; else their
    /// profile as member content with no membership (a person not in the room); nil when neither answers.
    private func mentionedProfile(of sender: ServerSearchSender, trace: TraceID) async -> JSONValue? {
        let options = ReadOptions(base: SendOptions(priority: .visible, trace: trace))
        if let type = try? EventType("m.room.member"),
            let event = try? await self.sender.read(
                GetRoomStateWithKey(roomId: sender.room, eventType: type, stateKey: StateKey(sender.user.rawValue), format: .event), scope: scope,
                options: options
            ).value
        {
            let content: JSONValue =
                if case .object(let root) = event, root["event_id"] != nil, let inner = root["content"] { inner } else { event }
            if case .object(let fields) = content, case .string(let membership)? = fields["membership"], membership == "join" || membership == "invite" {
                return content
            }
        }
        guard let profile = try? await self.sender.read(GetUserProfile(userId: sender.user), scope: scope, options: options).value else {
            return nil
        }
        var members: [JSONObject.Member] = []
        if let name = profile.displayname {
            members.append(JSONObject.Member(key: "displayname", value: .string(name)))
        }
        if let avatar = profile.avatarUrl {
            members.append(JSONObject.Member(key: "avatar_url", value: .string(avatar.rawValue)))
        }
        return members.isEmpty ? nil : .object(JSONObject(members: members))
    }
}
