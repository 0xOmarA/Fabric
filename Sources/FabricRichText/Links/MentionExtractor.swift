package import FabricCore

/// The user and room-wide mentions of a document (ES 1.7.4, DC 21.4): the composer's `m.mentions`, and the
/// mentions of legacy events that carry no `m.mentions`.
package enum MentionExtractor {
    /// The mentions of `document`, users in order of first appearance without duplicates.
    package static func mentions(in document: RichDocument) -> DocumentMentions {
        var collector = Collector()
        collector.visit(document.blocks)
        return DocumentMentions(users: collector.users, room: collector.room)
    }

    /// The rooms `document`'s room and message pills name, in order of first appearance without duplicates.
    package static func rooms(in document: RichDocument) -> [RoomOrAlias] {
        var collector = Collector()
        collector.visit(document.blocks)
        return collector.rooms
    }

    /// Walks a document collecting mentions.
    private struct Collector {
        /// Users found so far, in order.
        var users: [UserId] = []
        /// Whether `@room` was found.
        var room = RoomMention.absent
        /// Rooms named by room or message pills so far, in order.
        var rooms: [RoomOrAlias] = []

        /// Visits blocks.
        mutating func visit(_ blocks: [RichBlock]) {
            for block in blocks {
                switch block {
                case .paragraph(let content), .heading(_, let content):
                    visit(content)
                case .quote(let blocks), .maths(_, let blocks):
                    visit(blocks)
                case .list(_, let items):
                    items.forEach { visit($0) }
                case .table(let table):
                    if case .present(let caption) = table.caption {
                        visit(caption)
                    }
                    (table.header + table.body).forEach { row in row.cells.forEach { visit($0.content) } }
                case .details(let summary, let body):
                    visit(summary)
                    visit(body)
                case .codeBlock, .rule:
                    break
                }
            }
        }

        /// Visits inlines.
        mutating func visit(_ inlines: [RichInline]) {
            for inline in inlines {
                switch inline {
                case .mention(.user(let user), _, _):
                    if !users.contains(user) {
                        users.append(user)
                    }
                case .mention(.roomNotification, _, _):
                    room = .present
                case .mention(.room(let named, _), _, _), .mention(.event(let named, _, _), _, _):
                    if !rooms.contains(named) {
                        rooms.append(named)
                    }
                case .text, .inlineImage, .lineBreak:
                    break
                case .styled(_, let children), .link(_, let children), .colored(_, let children),
                    .spoiler(_, let children), .maths(_, let children):
                    visit(children)
                }
            }
        }
    }
}

/// The mentions a document makes.
package struct DocumentMentions: Sendable, Hashable {
    /// Mentioned users, in order of first appearance.
    package let users: [UserId]
    /// Whether the document mentions the whole room with `@room`.
    package let room: RoomMention

    /// Mentions from their parts: an event's own `m.mentions` read into the same shape, so an edit can tell which
    /// users its revision adds (ES 1.7.6).
    package init(users: [UserId], room: RoomMention) {
        self.users = users
        self.room = room
    }
}

/// Whether a document mentions the whole room.
package enum RoomMention: Sendable, Hashable {
    /// It contains an `@room` pill.
    case present
    /// It does not.
    case absent
}
