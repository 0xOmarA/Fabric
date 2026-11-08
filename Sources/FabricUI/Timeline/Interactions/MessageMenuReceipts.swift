package import AppKit
package import FabricCore
package import FabricPresentation
internal import FabricStrings
internal import FabricSync

/// The last section of a message's More actions menu (the product owner's design, 2026-11-08): what Slack never puts
/// under a message, Fabric keeps here. After a separator, drawn as the menu's other rows (`MessageMenu`):
///
/// - on a message the account sent, one row that is not clickable with where it stands: "Sending…" or a wait while it is
///   on its way, "Delivered 9:14 AM" once its server has it, "Not delivered · Limit reached" with the full reason under
///   it when it failed;
/// - on every stored message, "Seen by 3", which opens the list of who has read up to or past it, newest receipt first,
///   each with Slack's default avatar, their name and when they read it, at most 20 named and then a quiet "and 4 more"
///   row; "Not seen yet" (not clickable) while nobody has. The account itself and the message's sender never count, and
///   private receipts are never shown (the server does not share them).
///
/// The menu reads who has seen the message when it opens and does not follow receipts while it stays open; the Seen by
/// row reads "Seen by" until the read lands, then takes its count, and is left out where the store cannot say (a message
/// of an older window loaded apart from the live one). Menus are keyboard and VoiceOver reachable as AppKit draws them.
///
/// ```swift
/// let section = MessageMenuReceipts.append(to: menu, item: item, times: model.formatter, today: today)
/// section.fill(await model.readers(of: event), times: model.formatter, today: today, target: self, selector: #selector(open(_:)))
/// ```
@MainActor
package final class MessageMenuReceipts {
    /// The most people the Seen by list names; the rest are counted in its last row.
    package static let namedReaders = 20

    /// The menu the section is in, while it lives.
    private weak var menu: NSMenu?
    /// The separator that starts the section.
    private let separator: NSMenuItem
    /// The delivery row, on the account's own message.
    package let delivery: NSMenuItem?
    /// The Seen by row, on a stored message, until a read says the store cannot name its readers.
    package private(set) var seenBy: NSMenuItem?

    /// The section's rows, already in `menu`.
    private init(menu: NSMenu, separator: NSMenuItem, delivery: NSMenuItem?, seenBy: NSMenuItem?) {
        self.menu = menu
        self.separator = separator
        self.delivery = delivery
        self.seenBy = seenBy
    }

    // MARK: Building

    /// Appends the section for `item` to `menu`: a separator, the delivery row where the account sent it (its time
    /// written by `times`, alone on `today`) and the Seen by row, reading, where it is a stored message. Nothing is
    /// appended for a row that has neither.
    @discardableResult
    package static func append(to menu: NSMenu, item: TimelineItem, times: TimeFormatter, today: TranscriptToday) -> MessageMenuReceipts? {
        let delivery = delivery(of: item, times: times, today: today)
        let offersSeenBy = seenEvent(of: item) != nil
        guard delivery != nil || offersSeenBy else {
            return nil
        }
        menu.autoenablesItems = false
        let separator = NSMenuItem.separator()
        separator.isHidden = menu.items.allSatisfy(\.isHidden)
        menu.addItem(separator)
        let deliveryItem = delivery.map(row(of:))
        if let deliveryItem {
            menu.addItem(deliveryItem)
        }
        var seenItem: NSMenuItem?
        if offersSeenBy {
            let reading = MessageMenu.styledItem(title: L10n.actionsMenuSeenByReading(), symbol: .eye)
            reading.isEnabled = false
            menu.addItem(reading)
            seenItem = reading
        }
        return MessageMenuReceipts(menu: menu, separator: separator, delivery: deliveryItem, seenBy: seenItem)
    }

    /// Appends the delivery row of `item` to `menu`, after a separator, where the account sent it (an unsent message's fix
    /// menu, which has no Seen by row).
    package static func appendDelivery(of item: TimelineItem, to menu: NSMenu) {
        guard let delivery = delivery(of: item, times: .current, today: .unknown) else {
            return
        }
        menu.autoenablesItems = false
        if !menu.items.isEmpty {
            menu.addItem(.separator())
        }
        menu.addItem(row(of: delivery))
    }

    /// The delivery row's item: not clickable, its words with the symbol of where it stands, and the full reason under
    /// them where there is one.
    private static func row(of delivery: MenuDelivery) -> NSMenuItem {
        let item = MessageMenu.styledItem(title: delivery.title, symbol: delivery.symbol)
        item.subtitle = delivery.detail
        item.isEnabled = false
        return item
    }

    // MARK: Filling

    /// Fills the Seen by row with `seen`, read when the menu opened: the count and its list, "Not seen yet", or nothing
    /// where the store cannot say. A person chosen in the list sends `selector` to `target` with their `UserId` boxed as
    /// the item's represented object (`SeenByPerson`). Times are written by `times`, the time alone on `today` and with
    /// their day before it otherwise.
    package func fill(_ seen: SeenBy, times: TimeFormatter, today: TranscriptToday, target: AnyObject, selector: Selector) {
        guard let item = seenBy else {
            return
        }
        switch seen {
        case .unknown:
            leaveOutSeenBy()
        case .readers(let readers) where readers.isEmpty:
            item.title = L10n.actionsMenuNotSeenYet()
            item.isEnabled = false
        case .readers(let readers):
            item.title = L10n.actionsMenuSeenBy(count: readers.count)
            item.submenu = Self.list(of: readers, times: times, today: today, target: target, selector: selector)
            item.isEnabled = true
        }
    }

    /// Takes the Seen by row out, where nothing can say who has read the message, and the section's separator with it
    /// when no delivery row stands before it.
    package func leaveOutSeenBy() {
        guard let item = seenBy else {
            return
        }
        menu?.removeItem(item)
        seenBy = nil
        if delivery == nil {
            menu?.removeItem(separator)
        }
    }

    /// The Seen by list: each person newest first with their avatar, name and time, the time right-aligned in `metaText`
    /// as the menu's key hints are; at most `namedReaders`, then the count of the others.
    static func list(of readers: [NamedReader], times: TimeFormatter, today: TranscriptToday, target: AnyObject, selector: Selector) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let named = readers.prefix(namedReaders)
        let rows = named.map { reader in (reader: reader, name: name(of: reader), time: time(of: reader, times: times, today: today)) }
        let font = MessageMenu.font
        let hintFont = MessageMenu.hintFont
        let nameWidth = rows.map { ceil(($0.name as NSString).size(withAttributes: [.font: font]).width) }.max() ?? 0
        let timeWidth = rows.map { ceil(($0.time as NSString).size(withAttributes: [.font: hintFont]).width) }.max() ?? 0
        let paragraph = NSMutableParagraphStyle()
        paragraph.tabStops = [NSTextTab(textAlignment: .right, location: nameWidth + 24 + timeWidth)]
        for row in rows {
            let title = NSMutableAttributedString(string: row.name, attributes: [.font: font, .paragraphStyle: paragraph])
            if !row.time.isEmpty {
                title.append(
                    NSAttributedString(
                        string: "\t" + row.time, attributes: [.font: hintFont, .foregroundColor: FabricColor.color(.metaText), .paragraphStyle: paragraph]))
            }
            let item = NSMenuItem(title: row.name, action: selector, keyEquivalent: "")
            item.attributedTitle = title
            item.target = target
            item.representedObject = SeenByPerson(user: row.reader.reader.user)
            item.image = DefaultAvatarRenderer.image(DefaultAvatarPalette.pair(for: row.reader.reader.user.rawValue), side: 20)
            item.setAccessibilityLabel(row.time.isEmpty ? row.name : L10n.actionsMenuSeenByPerson(person: UserText(row.name), time: row.time))
            menu.addItem(item)
        }
        if readers.count > named.count {
            let more = NSMenuItem(title: L10n.actionsMenuSeenByMore(count: readers.count - named.count), action: nil, keyEquivalent: "")
            more.attributedTitle = NSAttributedString(string: more.title, attributes: [.font: hintFont, .foregroundColor: FabricColor.color(.metaText)])
            more.isEnabled = false
            menu.addItem(more)
        }
        return menu
    }

    // MARK: Facts

    /// Where `item`, a message the account sent, stands, for its delivery row; nil on anyone else's message and on rows
    /// that are not messages. An echo says where its send stands from its first moment ("Sending…", a wait, "Delivered",
    /// or its failure words with the reason under them); a placed message says its server has it, at the time its server
    /// gave it: the row's own time on `today`, the day and time written by `times` otherwise, as the Seen by list's are.
    package static func delivery(of item: TimelineItem, times: TimeFormatter, today: TranscriptToday) -> MenuDelivery? {
        if case .outgoing(let echo) = item.content {
            let reasons = SendingFixes.of(item)?.reasons.joined(separator: "\n")
            switch SendingState.asked(echo) {
            case .failure(let words):
                return MenuDelivery(title: words, detail: reasons, symbol: .exclamationmarkCircle)
            case .status(let words):
                if case .sent = echo.phase {
                    return MenuDelivery(title: words, detail: nil, symbol: .checkmark)
                }
                return MenuDelivery(title: words, detail: reasons, symbol: .clock)
            case .quiet:
                return MenuDelivery(title: L10n.timelineSending(), detail: nil, symbol: .clock)
            }
        }
        guard isMessage(item.content), case .item(.event) = item.id, let header = TimelineRowHeader.header(of: item.content), header.authorship == .own
        else {
            return nil
        }
        let sameDay = if case .known(let day) = today { (try? times.dayStamp(of: header.timestamp)) == day } else { false }
        let time = sameDay ? header.time : times.moment(of: header.timestamp)
        return MenuDelivery(title: L10n.timelineDeliveredAt(time: time), detail: nil, symbol: .checkmark)
    }

    /// The stored event whose readers the Seen by row lists: any message the store holds, the account's own or anyone
    /// else's; nil for a message on its way, which nobody can have read, and for rows that are not messages.
    package static func seenEvent(of item: TimelineItem) -> EventId? {
        guard isMessage(item.content), case .item(.event(let event)) = item.id else {
            return nil
        }
        return event
    }

    /// Whether `content` is a message: text, media, a location, a poll, or an encrypted message not shown yet.
    private static func isMessage(_ content: TimelineItemContent) -> Bool {
        switch content {
        case .message, .media, .location, .poll, .awaitingDecryption, .undecryptable: true
        case .call, .verificationRequest, .stateChange, .collapsedRun, .redacted, .unsupported, .gap, .boundary, .daySeparator, .readMarker, .outgoing:
            false
        }
    }

    /// A reader's name: their display name in the room, or their user ID when they have none.
    private static func name(of reader: NamedReader) -> String {
        guard case .named(let name) = reader.name else {
            return reader.reader.user.rawValue
        }
        return MenuText.name(name)
    }

    /// When a reader read the message, written by `times`: the time alone on `today`, the day and time otherwise; empty
    /// when the receipt carried no time.
    private static func time(of reader: NamedReader, times: TimeFormatter, today: TranscriptToday) -> String {
        guard let instant = reader.reader.readAt else {
            return ""
        }
        if case .known(let day) = today, (try? times.dayStamp(of: instant)) == day {
            return times.time(of: instant)
        }
        return times.moment(of: instant)
    }
}

/// Where a message the account sent stands, as its delivery row says it.
nonisolated package struct MenuDelivery: Sendable, Equatable {
    /// The row's words: "Sending…", a wait, "Delivered 9:14 AM", "Not delivered · Limit reached".
    package let title: String
    /// The full reason under the words, for a failure or a suspended wait.
    package let detail: String?
    /// The row's symbol: `clock` on its way, `checkmark` delivered, `exclamationmark.circle` failed.
    package let symbol: SymbolName
}

/// A person of the Seen by list, boxed for `representedObject`.
package final class SeenByPerson: NSObject {
    /// The person.
    package let user: UserId

    /// A box of `user`.
    init(user: UserId) {
        self.user = user
    }
}
