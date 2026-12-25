internal import FabricCore
internal import FabricStore
internal import FabricSync

/// Turns a timeline page into the rows the table shows (ES 1.8.5): classified events, collapsed runs of membership
/// changes, gap and boundary rows, day separators and the read marker. A pure function of the page and the
/// formatter, run off the main actor.
///
/// Gaps are rows, so events on both sides of a gap never read as contiguous (C44). A run of two or more membership
/// changes (with any hidden events between them) collapses into one row named by its first item; a single change
/// shows as itself. A line whose kind the conversation hides (`visibility`, DESIGN 3.8.8.7) is left out before the runs
/// fold, the day separators are placed and the read marker is placed: it counts in no run, splits no run, gives no day
/// a separator and holds no read marker. A day separator
/// precedes the first item of each day and is named by that item, so it keeps its identity when pages are prepended. The
/// read marker follows the last item at or before the read position, and only when someone else's message comes after
/// it.
///
/// A new room opens on its intro alone, as Slack's channels and DMs do ("You created this channel today.", `owner/01`,
/// `owner/02`): the creation shows no row, and the settings, name, topic, picture, encryption and the creator's own join
/// and profile that the creator sends right after `m.room.create`, before anyone else does anything, show nothing of
/// their own; the intro states who created the room, the name, the topic and the encryption once. The creator's
/// invitations show (folded with the joins that answer them) without ending the setup, so a name or topic the creator
/// sets after inviting folds too, and the creator's own join never counts among the joins. A direct conversation's
/// invitations, joins and profile changes of its opening show nothing either; a departure (the other person leaving or
/// declining, an invitation withdrawn) ends the opening and shows, so a conversation nobody else is in says why. A
/// later change shows as itself.
nonisolated struct TimelineBuilder {
    let classifier: EventClassifier
    /// The formatter of day separators.
    let formatter: TimeFormatter
    /// The kinds of activity lines the conversation leaves out (DESIGN 3.8.8).
    var visibility: ActivityLineVisibility = .everything

    /// Counts rows while looking through stored history in batches. Consecutive membership changes use one slot,
    /// and hidden events use none. The full window still goes through `rows(of:)` to join runs across batch boundaries.
    func historyPrefix(in rows: [SourceRow], drawingAtMost limit: Int) -> (stored: Int, drawn: Int) {
        var inMembershipRun = false
        return historyPrefix(in: rows, drawingAtMost: limit, inMembershipRun: &inMembershipRun)
    }

    func historyPrefix(in rows: [SourceRow], drawingAtMost limit: Int, inMembershipRun: inout Bool) -> (stored: Int, drawn: Int) {
        var count = 0
        for (index, row) in rows.enumerated() {
            let kind = entry(row).kind
            guard !hides(kind) else { continue }
            switch kind {
            case .hidden:
                break
            case .membership:
                if !inMembershipRun { count += 1 }
                inMembershipRun = true
            case .visible:
                count += 1
                inMembershipRun = false
            }
            if count == limit { return (index + 1, count) }
        }
        return (rows.count, count)
    }

    /// The rows of `page`, and the newest event it leaves out after the last row it shows.
    func rows(of page: TimelinePage) -> BuiltRows {
        let entries = page.rows.map(entry)
        // The last entry that shows: a row placed, or a membership change counted in a folded line. Every entry after it
        // is left out (hidden by a choice, folded into a new room's setup, or hidden by the classifier).
        var lastShown: Int? = nil
        var placed: [PlacedItem] = []
        var hiddenRemovals: Set<EventId> = []
        var run = PendingRun()
        var setup = CreationSetup.none
        var previousDate: ServerInstant?
        for (index, entry) in entries.enumerated() {
            if case .folding(let creator, let directness) = setup {
                if case .hidden = entry.kind {
                    continue
                }
                if isSetup(entry.kind, by: creator, in: directness) {
                    continue
                }
                if !Self.isInvitation(entry.kind, by: creator) {
                    setup = .none
                }
            }
            if case .visible(.stateChange(let change), _) = entry.kind, change.change == .created {
                setup = .folding(creator: change.header.sender, directness: page.directness)
                continue
            }
            // After the setup: a line folded into a new room's setup stays folded whatever is chosen (3.8.8.1, rule 2).
            if hides(entry.kind) {
                if case .visible(.redacted, _) = entry.kind, let event = entry.event {
                    hiddenRemovals.insert(event)
                }
                continue
            }
            defer {
                if let date = entry.timestamp { previousDate = date }
            }
            switch entry.kind {
            case .membership(let change):
                // An invite and tomorrow's acceptance belong under different
                // day dividers, even when no messages were sent in between.
                if run.startsAnotherDay(change) { placed.append(contentsOf: run.flush()) }
                run.add(change, id: entry.id, order: entry.order, timestamp: entry.timestamp)
                lastShown = index
            case .hidden:
                run.addHidden()
            case .visible(let content, let timestamp):
                placed.append(contentsOf: run.flush())
                let situated: TimelineItemContent
                if case .gap(let gap) = content {
                    situated = .gap(GapItem(gap: gap.gap, fill: gap.fill, after: previousDate))
                } else {
                    situated = content
                }
                placed.append(PlacedItem(item: TimelineItem(id: .item(entry.id), content: situated), order: entry.order, dated: timestamp))
                lastShown = index
            }
        }
        placed.append(contentsOf: run.flush())
        let leftOut = entries[(lastShown.map { $0 + 1 } ?? 0)...]
        return BuiltRows(
            hiddenRemovals: hiddenRemovals,
            items: withReadMarker(withDays(placed), position: page.readPosition),
            newestLeftOut: leftOut.last { $0.sender.map { $0 != classifier.account } ?? false }?.event)
    }

    /// Whether the conversation leaves `kind` out: an activity line of a hidden kind (`ActivityLineKind.of`), never a
    /// line no choice hides. Left out, it is as if the store did not hold it: unlike an event the classifier hides, it
    /// counts in no collapsed run ("A folded line counts only the lines shown", 3.8.8.7).
    private func hides(_ kind: EntryKind) -> Bool {
        switch kind {
        case .membership(let change): ActivityLines.hides(.stateChange(change), account: classifier.account, under: visibility)
        case .visible(let content, _): ActivityLines.hides(content, account: classifier.account, under: visibility)
        case .hidden: false
        }
    }

    /// Whether `kind` is an invitation `creator` sent: it shows, and the setup goes on after it.
    private static func isInvitation(_ kind: EntryKind, by creator: UserId) -> Bool {
        guard case .membership(let change) = kind, change.header.sender == creator, case .membership(let membership) = change.change else {
            return false
        }
        switch membership.kind {
        case .invited, .thirdPartyInviteBound: return membership.folding == .folds
        default: return false
        }
    }

    /// Whether `kind` is part of `creator`'s setup of a new room: a settings, name, topic, picture or encryption change
    /// the creator made, or the creator's own join or profile; in a direct conversation also every membership change of
    /// its opening that folds and is no departure (the invitation, the other person's join, the names both take), which
    /// Slack's DMs never show.
    private func isSetup(_ kind: EntryKind, by creator: UserId, in directness: Directness) -> Bool {
        switch kind {
        case .visible(.stateChange(let change), _):
            guard change.header.sender == creator else {
                return false
            }
            switch change.change {
            case .joinRules, .historyVisibility, .powerLevels, .canonicalAlias, .encryptionEnabled, .roomName(.some), .topic(.some), .avatar: return true
            default: return false
            }
        case .membership(let change):
            guard case .membership(let membership) = change.change else {
                return false
            }
            switch directness {
            case .direct:
                switch membership.kind {
                case .joined, .invited, .profileChanged, .thirdPartyInviteBound: return membership.folding == .folds
                default: return false
                }
            case .notDirect:
                // The creator's own direct invitation often reaches sync before m.direct. Fold just that
                // setup line immediately, leaving ordinary invitations and reasons visible.
                if creator == classifier.account, change.header.sender == creator, membership.directInvitation {
                    return membership.folding == .folds
                }
                guard change.header.sender == creator, membership.subject == creator else {
                    return false
                }
                switch membership.kind {
                case .joined, .profileChanged: return true
                default: return false
                }
            }
        case .visible, .hidden:
            return false
        }
    }

    /// The row `event` shows as on its own (a thread's root over the thread's rows): nil when it shows nothing of its
    /// own (a folded edit, a membership change, an event the classifier hides).
    func item(of event: SourceEvent) -> TimelineItem? {
        guard case .visible(let content) = classifier.classify(event) else {
            return nil
        }
        return TimelineItem(id: .item(event.rowName), content: content)
    }

    /// The classification of one row.
    private func entry(_ row: SourceRow) -> BuilderEntry {
        switch row.content {
        case .gap(let gap, let fill):
            return BuilderEntry(id: row.id, order: row.cursor.order, timestamp: nil, kind: .visible(.gap(GapItem(gap: gap, fill: fill)), .undated), event: nil, sender: nil)
        case .boundary(let boundary):
            return BuilderEntry(id: row.id, order: row.cursor.order, timestamp: nil, kind: .visible(.boundary(boundary), .undated), event: nil, sender: nil)
        case .event(let event):
            let kind: EntryKind =
                switch classifier.classify(event) {
                case .visible(let content): .visible(content, .dated(Self.anchor(of: row.id, event: event.id), event.timestamp, Self.authorship(of: content)))
                case .membership(let change): .membership(change)
                case .hidden: .hidden
                }
            return BuilderEntry(id: row.id, order: row.cursor.order, timestamp: event.timestamp, kind: kind, event: event.id, sender: event.sender)
        }
    }

    /// `items` with a day separator before the first dated item of each day.
    private func withDays(_ items: [PlacedItem]) -> [PlacedItem] {
        var result: [PlacedItem] = []
        result.reserveCapacity(items.count + 8)
        var lastDay: DayStamp?
        for item in items {
            if case .dated(let event, let timestamp, _) = item.dated, let day = try? formatter.dayStamp(of: timestamp), day != lastDay {
                lastDay = day
                let separator = DaySeparatorItem(day: day, text: formatter.day(of: timestamp))
                result.append(
                    PlacedItem(item: TimelineItem(id: .daySeparator(day, before: event), content: .daySeparator(separator)), order: item.order, dated: .undated))
            }
            result.append(item)
        }
        return result
    }

    /// `items` with the read marker after the last item at or before `position`, when someone else's item follows; or,
    /// for the first unread event (`.before`), right above that event, after any introduction and day divider.
    private func withReadMarker(_ items: [PlacedItem], position: ReadMarkerSource) -> [TimelineItem] {
        if case .before(let key) = position {
            var result = items.map(\.item)
            guard let index = items.firstIndex(where: { $0.order == key && $0.isEvent }) else {
                return result
            }
            result.insert(TimelineItem(id: .readMarker, content: .readMarker), at: index)
            return result
        }
        guard case .after(let key) = position,
            let index = items.lastIndex(where: { $0.order <= key && $0.isEvent }),
            items[(index + 1)...].contains(where: { if case .dated(_, _, .others) = $0.dated { true } else { false } })
        else {
            return items.map(\.item)
        }
        var result = items.map(\.item)
        result.insert(TimelineItem(id: .readMarker, content: .readMarker), at: index + 1)
        return result
    }

    /// Who sent the event an item shows.
    private static func authorship(of content: TimelineItemContent) -> Authorship {
        header(of: content)?.authorship ?? .others
    }

    /// The anchor a day divider above the row `id` showing `event` is named by: the transaction an own event was sent
    /// under, as its echo's divider was (`TimelineModel.dated`), else the event.
    static func anchor(of id: TimelineItemID, event: EventId) -> AnchorID {
        if case .outgoing(let transaction) = id {
            return .outgoing(transaction)
        }
        return .event(event)
    }

    /// The event header of an item, when it shows one event.
    static func header(of content: TimelineItemContent) -> EventHeader? {
        switch content {
        case .message(let item): item.header
        case .media(let item): item.header
        case .location(let item): item.header
        case .call(let item): item.header
        case .poll(let item): item.header
        case .stateChange(let item): item.header
        case .verificationRequest(let header, _), .redacted(let header), .awaitingDecryption(let header), .undecryptable(let header, _),
            .unsupported(let header, _), .fromUnverifiedDevice(let header):
            header
        case .collapsedRun, .gap, .windowEdge, .boundary, .daySeparator, .readMarker, .outgoing: nil
        }
    }
}

/// Whether the rows after a room's creation are its creator's setup, which folds into the creation row.
nonisolated private enum CreationSetup {
    /// They are not, or the setup ended.
    case none
    /// They are, while `creator` keeps setting the room up; a direct conversation's opening folds its memberships too.
    case folding(creator: UserId, directness: Directness)
}

/// One row before collapsing.
nonisolated private struct BuilderEntry {
    /// DC's identity.
    let id: TimelineItemID
    /// Its key.
    let order: OrderKey
    /// Its event's timestamp, for events.
    let timestamp: ServerInstant?
    /// How it shows.
    let kind: EntryKind
    /// Its event, for events.
    let event: EventId?
    /// Its event's sender, for events.
    let sender: UserId?
}

/// The rows a builder made of a page.
nonisolated struct BuiltRows {
    let hiddenRemovals: Set<EventId>
    /// The rows, oldest first.
    let items: [TimelineItem]
    /// The newest event from someone other than the account after the last row shown: left out by a choice of activity
    /// lines, folded into a new room's setup or hidden by the classifier (a reaction, an edit). Nil when a row shows
    /// after every such event.
    let newestLeftOut: EventId?
}

/// How a row shows before collapsing.
nonisolated private enum EntryKind {
    case visible(TimelineItemContent, Dating)
    /// As a membership change that may collapse.
    case membership(StateChangeItem)
    /// Not at all, but it counts in a collapsed run.
    case hidden
}

/// Whether an item belongs to a day.
nonisolated private enum Dating {
    /// It shows an event, named by this anchor (its event ID, or the transaction this device sent it under), at this
    /// time and of this authorship.
    case dated(AnchorID, ServerInstant, Authorship)
    /// A gap, boundary or separator.
    case undated
}

/// An item with its key and dating.
nonisolated private struct PlacedItem {
    let item: TimelineItem
    /// The key of its first row.
    let order: OrderKey
    /// Its day and authorship.
    let dated: Dating

    /// Whether the item shows events (a read position can follow it).
    var isEvent: Bool {
        if case .dated = dated { true } else { false }
    }
}

/// Membership changes and hidden events waiting to be placed as one item or a collapsed run.
nonisolated private struct PendingRun {
    private var changes: [RunChange] = []
    /// Hidden events since the first change.
    private var hidden = 0

    func startsAnotherDay(_ change: StateChangeItem) -> Bool {
        guard let previous = changes.last?.item.header.day, let day = change.header.day else { return false }
        return previous != day
    }

    /// Adds a membership change.
    mutating func add(_ change: StateChangeItem, id: TimelineItemID, order: OrderKey, timestamp: ServerInstant?) {
        changes.append(RunChange(item: change, id: id, order: order, timestamp: timestamp))
    }

    /// Counts a hidden event when a run has started (hidden events alone show nothing).
    mutating func addHidden() {
        if !changes.isEmpty {
            hidden += 1
        }
    }

    /// The placed form of the run: nothing, the single change, or one collapsed row; then empties the run.
    mutating func flush() -> [PlacedItem] {
        defer {
            changes.removeAll()
            hidden = 0
        }
        guard let first = changes.first else {
            return []
        }
        let dating: Dating =
            switch (first.timestamp, first.id) {
            case (.some(let timestamp), .event(let event)): .dated(.event(event), timestamp, first.item.header.authorship)
            case (.none, _), (.some, _): .undated
            }
        guard changes.count > 1 else {
            return [PlacedItem(item: TimelineItem(id: .item(first.id), content: .stateChange(first.item)), order: first.order, dated: dating)]
        }
        let memberships = changes.compactMap { change -> MembershipChange? in
            if case .membership(let membership) = change.item.change { membership } else { nil }
        }
        let rows = changes.map { change in
            var item = change.item
            item.showsProfileDetails = true
            return TimelineItem(id: .item(change.id), content: .stateChange(item))
        }
        let run = CollapsedRun(changes: memberships, hiddenEvents: hidden, time: first.item.header.time, rows: rows)
        return [PlacedItem(item: TimelineItem(id: .collapsed(first: first.id), content: .collapsedRun(run)), order: first.order, dated: dating)]
    }
}

/// One membership change of a run.
nonisolated private struct RunChange {
    let item: StateChangeItem
    /// Its row's identity.
    let id: TimelineItemID
    /// Its key.
    let order: OrderKey
    let timestamp: ServerInstant?
}
