package import FabricCore
package import FabricE2EE
package import FabricStore
internal import FabricSync

/// The shown message and the room's known names for the people it mentions.
nonisolated package struct SearchMessageItem: Sendable {
    /// The classified message.
    package let row: TimelineItem
    /// The people its pills name, read in the same snapshot.
    package let mentionedNames: [UserId: UserText]

    /// A message of these parts.
    package init(row: TimelineItem, mentionedNames: [UserId: UserText]) {
        self.row = row
        self.mentionedNames = mentionedNames
    }
}

/// The messages of a page's hits as their conversations show them (the owner's report of 2026-11-18: a result's text is
/// drawn by the code that draws the message in the conversation): each hit's stored event read and classified as the
/// transcript, the Pins tab and the Mentions list classify it, so a result draws its pills, links, code, emoji,
/// formatting and its sender's picture as the conversation does.
nonisolated package protocol SearchMessageItemReading: Sendable {
    /// The timeline items of `records` this Mac holds, by event; a hit it cannot read is left out (its card falls back
    /// to the record's text).
    func items(of records: [SearchPageRecord]) async -> [EventId: SearchMessageItem]
}

/// The items read from the account's store.
nonisolated package struct StoreSearchMessageItems: SearchMessageItemReading {
    /// The store's readers.
    private let readers: ReaderPool
    /// The account's own device, whose user decides what is the account's.
    private let own: OwnDevice
    /// The times' formatter.
    private let formatter: TimeFormatter

    /// Items read through `readers` for `own`, their times by `formatter`.
    package init(readers: ReaderPool, own: OwnDevice, formatter: TimeFormatter) {
        self.readers = readers
        self.own = own
        self.formatter = formatter
    }

    /// The items of `records`, read in one snapshot.
    package func items(of records: [SearchPageRecord]) async -> [EventId: SearchMessageItem] {
        let own = own
        let formatter = formatter
        let read = try? await readers.read { snapshot throws(StoreFailure) -> [EventId: SearchMessageItem] in
            var items: [EventId: SearchMessageItem] = [:]
            var names: [RoomId: SenderNames] = [:]
            for record in records {
                guard case .interned(let nid) = try snapshot.lookup(record.room) else {
                    continue
                }
                let source = try SourceEventReader(
                    room: record.room, own: own, clear: try ClearArrival.room(record.room, in: snapshot), names: names[record.room] ?? SenderNames()
                ).referenced(record.event, in: snapshot)
                names[record.room] = source.names
                let classifier = EventClassifier(
                    account: own.user, thread: .main, serverNotices: try ServerNoticeRoom.of(nid, in: snapshot), formatter: formatter)
                if case .shown(let content) = classifier.referenced(source.source) {
                    var mentioned: [UserId: UserText] = [:]
                    if case .stored(let event) = source.source {
                        var roomNames = source.names
                        mentioned = try MentionedPeople.names(in: [event], room: record.room, names: &roomNames, snapshot: snapshot).named
                        names[record.room] = roomNames
                    }
                    items[record.event] = SearchMessageItem(
                        row: TimelineItem(id: .item(.event(record.event)), content: content), mentionedNames: mentioned)
                }
            }
            return items
        }
        return read?.value ?? [:]
    }
}
