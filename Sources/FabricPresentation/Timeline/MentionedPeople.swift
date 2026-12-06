internal import FabricCore
internal import FabricE2EE
internal import FabricJSON
internal import FabricStore
internal import FabricSync
internal import Foundation

/// The names of the people a page's messages mention, read with the page (owner report R14: a mention of a person
/// showed their Matrix ID until one of their own messages was shown). A pill names a person as this Mac knows them
/// (`TimelineMentionNames`), and it learned names only from the senders of the rows shown; the page now also names, by
/// the same reader the rows' senders are named by (`SenderNames`: the room's members, then the member events stored
/// from pages, searches and lookups), every person a message mentions, from what the store holds, with no request to
/// the server. A person the store knows nothing of has no name here, and their pill shows their user ID: never the
/// text the sender wrapped the link in (DESIGN.md "Pills", the hostile-input audit's A7).
///
/// The people come from each shown revision's content: its `m.mentions.user_ids` and the person links of its
/// `formatted_body` (`https://matrix.to/#/@…` and `matrix:u/…`). Reading the links from the HTML's text rather than
/// its parsed document can find a link the document does not draw as a pill; a name read for it is never shown.
nonisolated enum MentionedPeople {
    /// The people one page names at most, so a page of messages naming many people reads a bounded number of names.
    static let limit = 64

    /// The events of `rows`.
    static func events(of rows: [SourceRow]) -> [SourceEvent] {
        rows.compactMap { row in
            if case .event(let event) = row.content { event } else { nil }
        }
    }

    /// The names of the people `events` mention in `room`, by person (a person without a name other than their user ID
    /// is left out), and the people of whom the store holds nothing at all: no member of the room, no stored member
    /// event, whom the loader asks the server for once (`EventFetching.resolveMentioned`).
    static func names(in events: [SourceEvent], room: RoomId, names: inout SenderNames, snapshot: borrowing ReadTransaction) throws(StoreFailure)
        -> (named: [UserId: UserText], unknown: [UserId])
    {
        var people: [UserId] = []
        var seen: Set<UserId> = []
        for event in events {
            for user in users(in: event) where seen.insert(user).inserted {
                people.append(user)
            }
            if people.count >= limit {
                break
            }
        }
        var named: [UserId: UserText] = [:]
        var unknown: [UserId] = []
        for user in people.prefix(limit) {
            switch try names.name(of: user, in: room, snapshot: snapshot) {
            case .named(let name) where name != UserText(user.rawValue): named[user] = name
            case .named: break
            case .notNamed: unknown.append(user)
            }
        }
        return (named, unknown)
    }

    /// The people `event`'s shown content mentions: of its original and of its edit's new content.
    static func users(in event: SourceEvent) -> [UserId] {
        contents(of: event).flatMap(users(inContent:))
    }

    /// The bytes of `event`'s shown contents: its original's and its edit's; none when redacted or unreadable.
    static func contents(of event: SourceEvent) -> [[UInt8]] {
        guard event.redaction == .none else {
            return []
        }
        var contents: [[UInt8]] = []
        switch event.decryption {
        case .notEncrypted:
            if let content = try? JSONDocument.parse(event.raw).root.member("content") {
                contents.append(content.raw.bytes)
            }
        case .decrypted(let decrypted):
            contents.append(decrypted.content.bytes)
        case .undecryptable, .pending, .defective:
            break
        }
        switch event.edit {
        case .unedited, .edited(.notDecrypted):
            break
        case .edited(.clear(let envelope)):
            if let content = try? JSONDocument.parse(envelope.raw).root.member("content") {
                contents.append(content.raw.bytes)
            }
        case .edited(.decrypted(let decrypted, _)):
            contents.append(decrypted.content.bytes)
        }
        return contents
    }

    /// The people one content names: its `m.mentions.user_ids`, then the person links of its `formatted_body`, and the
    /// same of its `m.new_content` when it is an edit's.
    static func users(inContent bytes: [UInt8]) -> [UserId] {
        guard let root = try? JSONDocument.parse(bytes).root else {
            return []
        }
        var found: [UserId] = []
        for content in [root, root["m.new_content"]].compactMap({ $0 }) {
            if let ids = try? content["m.mentions"]?["user_ids"]?.elements() {
                found += ids.compactMap { try? UserId($0.string()) }
            }
            if let html = try? content["formatted_body"]?.string() {
                found += linkedUsers(in: html)
            }
        }
        return found
    }

    /// The user IDs the person links of `html` name: `https://matrix.to/#/` or `matrix:u/` followed by a user ID,
    /// percent-encoded or not, up to the end of the link's address.
    static func linkedUsers(in html: String) -> [UserId] {
        var found: [UserId] = []
        for prefix in ["matrix.to/#/", "matrix:u/"] {
            var rest = html[...]
            while let range = rest.range(of: prefix) {
                rest = rest[range.upperBound...]
                let address = rest.prefix { !"\"'<> ?/\\&".contains($0) }
                let decoded = String(address).removingPercentEncoding ?? String(address)
                let text = prefix == "matrix:u/" ? "@" + decoded : decoded
                if text.hasPrefix("@"), let user = try? UserId(text) {
                    found.append(user)
                }
            }
        }
        return found
    }
}
