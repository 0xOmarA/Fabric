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
/// - on a message the account sent that some people's devices cannot read (this Mac withheld its key from them,
///   `UnreadablePerson`), one row per person under the delivery row, not clickable, with what the user can do under it:
///   "Ava Chen can't read this on a device they haven't verified" over "Ask them to verify their devices. Your next
///   messages will reach them."; at most five people, then "3 more people can't read this on some of their devices". The
///   sent row itself stays an ordinary message, so no send alarms;
/// - on every stored message, "Seen by 3", which opens the list of who has read up to or past it, newest receipt first,
///   each with Slack's default avatar, their name and "at 9:14 AM" where their read position is this message or "by 9:14
///   AM" where it is a later one (the server keeps one position per person, so that is all it can say), at most 20 named
///   and then "Show All 76", which opens the Seen by sheet with everyone (owner R4, 2026-11-17); "Not seen yet" (not
///   clickable) while nobody has. The account itself and the message's sender never count, and
///   private receipts are never shown (the server does not share them).
///
/// The menu reads who has seen the message when it opens and does not follow receipts while it stays open; the Seen by
/// row reads "Seen by" until the read lands. It shows the count, the empty result or a read failure at the same spot.
/// Events in older windows apart from the live sequence have no receipt row. AppKit supplies menu navigation.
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
    /// The Seen by row, on a stored message, while it is reading or has a result to report.
    package private(set) var seenBy: NSMenuItem?
    /// The Seen by list's people with their pictures, which take each picture as it arrives.
    private var people: [(item: NSMenuItem, photo: MxcUri, user: UserId)] = []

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

    /// The most people the rows of who cannot read the message name; the rest are counted in one row.
    package static let namedUnreadable = 5

    /// The rows naming who cannot read the message, under the delivery row (tests read them).
    package private(set) var unreadable: [NSMenuItem] = []

    /// Puts the rows of `people`, who cannot read the message, under the delivery row; nothing when everyone can or the
    /// section has no delivery row.
    package func showUnreadable(_ people: [UnreadablePerson], verifyThisMac: (() -> Void)? = nil) {
        guard let menu, let delivery, unreadable.isEmpty, let index = menu.items.firstIndex(of: delivery) else {
            return
        }
        unreadable = Self.rows(of: people, verifyThisMac: verifyThisMac)
        guard !unreadable.isEmpty else { return }
        let details = NSMenu()
        details.autoenablesItems = false
        unreadable.forEach(details.addItem)
        let entry = NSMenuItem(title: "Delivery Details", action: nil, keyEquivalent: "")
        entry.submenu = details
        menu.insertItem(entry, at: index + 1)
    }

    /// The rows of `people`: one per person and reason with what the user can do under it, at most `namedUnreadable`
    /// people, then the count of the others.
    package static func rows(of people: [UnreadablePerson], verifyThisMac: (() -> Void)? = nil) -> [NSMenuItem] {
        var named: [UserId] = []
        var rows: [NSMenuItem] = []
        for person in people {
            // A message sent from this unverified Mac: one short row, drawn as a working item in the menu's ordinary ink
            // (never a dim disabled one), its reason under it, and choosing it starts verifying this Mac (the critic's A125).
            if case .sentFromUnverifiedMac = person.reason {
                let words = Self.words(of: person)
                let target = VerifyThisMacTarget(perform: verifyThisMac)
                let item = MessageMenu.styledItem(title: words.title, symbol: .exclamationmarkShield, action: #selector(VerifyThisMacTarget.choose(_:)))
                item.target = target
                // The menu holds its items, and an item holds its target only weakly: the represented object keeps it.
                item.representedObject = target
                item.subtitle = words.fix
                item.isEnabled = verifyThisMac != nil
                item.setAccessibilityLabel(words.title + ". " + words.fix)
                rows.append(item)
                // The row speaks of this account itself: never counted among the "more" people below.
                named.append(person.user)
                continue
            }
            if !named.contains(person.user) {
                guard named.count < namedUnreadable else {
                    continue
                }
                named.append(person.user)
            }
            let words = Self.words(of: person)
            let item = MessageMenu.styledItem(title: words.title, symbol: .exclamationmarkShield)
            item.subtitle = words.fix
            item.isEnabled = false
            item.identifier = MenuCard.information
            item.setAccessibilityLabel(words.title + ". " + words.fix)
            rows.append(item)
        }
        let others = Set(people.map(\.user)).subtracting(named).count
        if others > 0 {
            let title = others == 1 ? L10n.actionsMenuUnreadableMoreOne() : L10n.actionsMenuUnreadableMore(count: others)
            let more = MessageMenu.styledItem(title: title, symbol: .exclamationmarkShield)
            more.isEnabled = false
            more.identifier = MenuCard.information
            rows.append(more)
        }
        return rows
    }

    /// The row's words for `person` and what the user can do.
    static func words(of person: UnreadablePerson) -> (title: String, fix: String) {
        switch person.reason {
        case .unsignedDevices(let count):
            (
                count == 1
                    ? L10n.actionsMenuUnreadableUnsignedOne(person: person.name) : L10n.actionsMenuUnreadableUnsignedMany(person: person.name, count: count),
                L10n.actionsMenuUnreadableUnsignedFix()
            )
        case .noVerification:
            (L10n.actionsMenuUnreadableNoVerification(person: person.name), L10n.actionsMenuUnreadableNoVerificationFix())
        case .unverifiedPerson:
            (L10n.actionsMenuUnreadableUnverifiedPerson(person: person.name), L10n.actionsMenuUnreadableUnverifiedPersonFix())
        case .unreachable(let count):
            (
                count == 1
                    ? L10n.actionsMenuUnreadableUnreachableOne(person: person.name)
                    : L10n.actionsMenuUnreadableUnreachableMany(person: person.name, count: count),
                L10n.actionsMenuUnreadableUnreachableFix()
            )
        case .serverUnreachable:
            (L10n.actionsMenuUnreadableServerUnreachable(person: person.name), L10n.actionsMenuUnreadableServerUnreachableFix())
        case .devicesPending:
            (L10n.actionsMenuUnreadablePending(person: person.name), L10n.actionsMenuUnreadablePendingFix())
        case .listedWrongly(let count):
            (
                count == 1
                    ? L10n.actionsMenuUnreadableListedWronglyOne(person: person.name)
                    : L10n.actionsMenuUnreadableListedWronglyMany(person: person.name, count: count),
                L10n.actionsMenuUnreadableListedWronglyFix()
            )
        case .sentFromUnverifiedMac:
            (L10n.actionsMenuUnreadableThisMacUnverified(), L10n.actionsMenuUnreadableThisMacUnverifiedFix())
        }
    }

    /// Fills the Seen by row with the read's count and list, empty result or error. An uncovered event has no row.
    /// A person chosen in the list sends `selector` to `target` with their `UserId` boxed as
    /// the item's represented object (`SeenByPerson`). Times are written by `times`, the time alone on `today` and with
    /// their day before it otherwise.
    package func fill(
        _ seen: SeenBy, times: TimeFormatter, today: TranscriptToday, target: AnyObject, selector: Selector, photos: [PersonPhoto: CGImage] = [:],
        showAll: SeenByShowAll? = nil
    ) {
        guard let item = seenBy else {
            return
        }
        switch seen {
        case .unknown:
            leaveOutSeenBy()
        case .unavailable:
            item.title = L10n.actionsMenuSeenByUnavailable()
            item.submenu = nil
            item.isEnabled = false
            people = []
        case .readers(let readers) where readers.isEmpty:
            item.title = L10n.actionsMenuNotSeenYet()
            item.isEnabled = false
        case .readers(let readers):
            item.title = L10n.actionsMenuSeenBy(count: readers.count)
            let list = Self.list(of: readers, times: times, today: today, target: target, selector: selector, photos: photos, showAll: showAll)
            item.submenu = list
            item.isEnabled = true
            people = zip(list.items, readers.prefix(Self.namedReaders)).compactMap { entry, reader in
                reader.avatar.map { (entry, $0, reader.reader.user) }
            }
        }
    }

    /// Shows the pictures of `photos` on the Seen by list's people who have one, in place of their default avatar (C28).
    package func showPhotos(_ photos: [PersonPhoto: CGImage]) {
        for person in people {
            guard let image = photos[PersonPhoto(uri: person.photo, pixels: TimelinePeoplePhotos.rowPixels)], let box = person.item.representedObject as? SeenByPerson
            else {
                continue
            }
            box.face = .photo(image)
            person.item.image = Self.image(of: box.face)
        }
    }

    /// What each person of the Seen by list's avatar shows (tests read it): their picture once decoded, else their
    /// default avatar.
    package var listedFaces: [UserId: AvatarContent] {
        var faces: [UserId: AvatarContent] = [:]
        for entry in seenBy?.submenu?.items ?? [] {
            if let person = entry.representedObject as? SeenByPerson {
                faces[person.user] = person.face
            }
        }
        return faces
    }

    /// The 20 pt image of a Seen by row's avatar.
    static func image(of face: AvatarContent) -> NSImage {
        let side: CGFloat = 20
        switch face {
        case .photo(let photo):
            let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
                let radius = FabricMetric.avatarRadius(side: side)
                NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).addClip()
                NSGraphicsContext.current?.cgContext.draw(photo, in: rect)
                return true
            }
            return image
        case .defaultAvatar, .roomMonogram, .personNotKnown:
            return face.image(side: side)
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
    /// as the menu's key hints are; at most `namedReaders`, then "Show All 76", which sends `showAll`'s action to its
    /// target with the box as the item's represented object, to open the Seen by sheet with everyone.
    static func list(
        of readers: [NamedReader], times: TimeFormatter, today: TranscriptToday, target: AnyObject, selector: Selector, photos: [PersonPhoto: CGImage] = [:],
        showAll: SeenByShowAll? = nil
    ) -> NSMenu {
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
            let person = SeenByPerson(
                user: row.reader.reader.user,
                face: TimelinePeoplePhotos.content(of: row.reader.avatar, user: row.reader.reader.user.rawValue, in: photos))
            item.representedObject = person
            item.image = image(of: person.face)
            item.setAccessibilityLabel(row.time.isEmpty ? row.name : L10n.actionsMenuSeenByPerson(person: UserText(row.name), time: row.time))
            menu.addItem(item)
        }
        if readers.count > named.count {
            menu.addItem(.separator())
            let all = NSMenuItem(title: L10n.actionsMenuSeenByShowAll(count: readers.count), action: showAll?.action, keyEquivalent: "")
            all.attributedTitle = NSAttributedString(string: all.title, attributes: [.font: font])
            all.target = showAll?.target
            all.identifier = MenuCard.pinnedAction
            all.representedObject = showAll
            showAll?.count = readers.count
            all.isEnabled = showAll != nil
            menu.addItem(all)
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
            case .notice(let title, let text):
                return MenuDelivery(title: title, detail: text, symbol: .infoCircle)
            case .status(let words):
                if case .sent = echo.phase {
                    // Its server has it: the time is the one its row shows, when the timeline first showed it.
                    let title = echo.stamp.map { L10n.timelineDeliveredAt(time: when($0.instant, shown: $0.time, times: times, today: today)) } ?? words
                    return MenuDelivery(title: title, detail: nil, symbol: .checkmark)
                }
                return MenuDelivery(title: words, detail: reasons, symbol: .clock)
            case .quiet:
                return MenuDelivery(title: L10n.timelineSending(), detail: nil, symbol: .clock)
            }
        }
        guard isMessage(item.content), item.shownEvent != nil, let header = TimelineRowHeader.header(of: item.content), header.authorship == .own
        else {
            return nil
        }
        return MenuDelivery(title: L10n.timelineDeliveredAt(time: when(header.timestamp, shown: header.time, times: times, today: today)), detail: nil, symbol: .checkmark)
    }

    /// When `instant` was, as the menu's rows write it: `shown`, its row's own time, on `today`; the day and time otherwise,
    /// without the year in the current year as Slack writes them ("Oct 28 at 10:00 AM").
    private static func when(_ instant: ServerInstant, shown: String, times: TimeFormatter, today: TranscriptToday) -> String {
        guard case .known(let day) = today else {
            return times.moment(of: instant)
        }
        return (try? times.dayStamp(of: instant)) == day ? shown : times.moment(of: instant, inTheYearOf: day)
    }

    /// The stored event whose readers the Seen by row lists: any message the store holds, the account's own or anyone
    /// else's; nil for a message on its way, which nobody can have read, and for rows that are not messages.
    package static func seenEvent(of item: TimelineItem) -> EventId? {
        guard isMessage(item.content), let event = item.shownEvent else {
            return nil
        }
        return event
    }

    /// Whether `content` is a message: text, media, a location, a poll, or an encrypted message not shown yet.
    private static func isMessage(_ content: TimelineItemContent) -> Bool {
        switch content {
        case .message, .media, .location, .poll, .awaitingDecryption, .undecryptable, .fromUnverifiedDevice: true
        case .call, .verificationRequest, .stateChange, .collapsedRun, .redacted, .unsupported, .gap, .windowEdge, .boundary, .daySeparator, .readMarker, .outgoing:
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
    package static func time(of reader: NamedReader, times: TimeFormatter, today: TranscriptToday) -> String {
        guard let instant = reader.reader.readAt else {
            return ""
        }
        let moment = when(instant, shown: times.time(of: instant), times: times, today: today)
        return reader.reader.atMessage ? L10n.seenByAtTime(time: moment) : L10n.seenByByTime(time: moment)
    }

    /// A reader's name as the Seen by list and sheet write it: their disambiguated name in the room, else their ID.
    package static func displayName(of reader: NamedReader) -> String {
        name(of: reader)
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
    /// What their row's avatar shows: their picture once decoded, else their default avatar.
    package var face: AvatarContent

    /// A box of `user` showing `face`.
    init(user: UserId, face: AvatarContent) {
        self.user = user
        self.face = face
    }
}

/// What "Show All" of a Seen by list opens: the message whose readers it lists and the sender left out of them, with the
/// action and target the item sends.
@MainActor
package final class SeenByShowAll: NSObject {
    /// The message.
    package let event: EventId
    /// The message's sender, who never counts as a reader.
    package let sender: UserId?
    /// What the item sends.
    package let action: Selector
    /// Where it sends it.
    package weak var target: AnyObject?
    /// How many readers the menu counted, which the sheet's title shows until its own read says.
    package var count: Int?

    /// A box for `event`'s readers without `sender`, sending `action` to `target`.
    package init(event: EventId, sender: UserId?, action: Selector, target: AnyObject) {
        self.event = event
        self.sender = sender
        self.action = action
        self.target = target
    }
}

/// What the message menu's row about a message sent from this unverified Mac does when chosen: starts verifying this Mac.
package final class VerifyThisMacTarget: NSObject {
    /// The start of the verification; nil leaves the row informative only.
    private let perform: (() -> Void)?

    /// A target that runs `perform`.
    package init(perform: (() -> Void)?) {
        self.perform = perform
    }

    /// The row was chosen.
    @objc package func choose(_ sender: Any?) {
        perform?()
    }
}
