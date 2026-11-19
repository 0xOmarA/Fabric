internal import FabricCore
internal import FabricE2EE
internal import FabricSearch
package import FabricStore
internal import FabricSync

/// The conversations `search_messages` covers under one grant (agent access 15.17, 4.10; search spec C1, 2.4), read in
/// one snapshot: every room the account is joined to or has left, split by the grant's own rule
/// (`RoomVisibilityReading`) before anything else of a room is read, so a hidden conversation's name, link servers and
/// history are never read, only counted. Each shown conversation comes with its name as the sidebar shows it, whether
/// it is encrypted, the servers a link to its messages names (`PermalinkServers`) and how far back this Mac holds it
/// (`SearchedHistoryReading`). A room whose encryption the store does not know yet counts as encrypted, so the
/// server is never asked about it (C3).
///
/// ```swift
/// let conversations = try await account.read(SearchConversationReads.self).conversations()
/// ```
package struct SearchConversationReads: AgentReadable {
    /// The account's readers and the grant's room filter.
    private let scope: AccountReadScope

    /// The reads over `scope`.
    package init(scope: AccountReadScope) {
        self.scope = scope
    }

    /// The conversations the grant shows, with their facts, and those it hides.
    package func conversations() async throws(StoreFailure) -> SearchConversations {
        let rule = scope.rooms
        return try await scope.readers.read { snapshot throws(StoreFailure) -> SearchConversations in
            guard case .bound(let user) = try IdentityBindingStore.user(in: snapshot) else {
                return SearchConversations(shown: [:], hidden: [])
            }
            let facts = RoomFacts(account: user)
            var shownRooms: [RoomId] = []
            var hidden: Set<RoomId> = []
            for room in try SearchedRooms.of(in: snapshot) {
                let visibility = try RoomVisibilityReading.read(room, in: snapshot)
                guard let membership = visibility.membership, [OwnMembership.joined, .left].contains(membership) else {
                    continue
                }
                guard visibility.shown(in: [.joined, .left], under: rule) else {
                    hidden.insert(room)
                    continue
                }
                shownRooms.append(room)
            }
            let reach = try SearchedHistoryReading.of(shownRooms, in: snapshot)
            var shown: [RoomId: ConversationFacts] = [:]
            for room in shownRooms {
                let name: UserText
                switch try RoomSummaryRead.summary(of: room, in: snapshot) {
                case .summarised(let summary): name = UntrustedText.sidebarName(summary.displayName)
                default: name = UserText(room.rawValue)
                }
                // C3: only a room the store knows is unencrypted is ever named to the server.
                let unencrypted: Bool
                if case .unencrypted = try facts.encryption(of: room, in: snapshot) { unencrypted = true } else { unencrypted = false }
                shown[room] = ConversationFacts(
                    name: name, encrypted: !unencrypted, via: try PermalinkServers.read(of: room, facts: facts, in: snapshot),
                    reach: reach[room])
            }
            return SearchConversations(shown: shown, hidden: hidden)
        }.value
    }
}
