import AppKit
import FabricTestViews
import struct FabricComponents.SidebarRowPlate
import enum FabricComponents.StandardRowGeometry
import enum FabricComponents.UnreadMentionsDirection
import FabricCore
@testable import FabricPresentation
import FabricProtocol
import FabricStore
import FabricRuntime
import FabricStrings
import FabricSync
import FabricTestTime
import FabricTextLayout
import FabricUI
import Foundation
import Testing

/// The Home list's sections, rows and header (DESIGN.md 3.4.2 to 3.4.4, 3.5.7): which section a room goes in, what a
/// collapsed section and the Unread and tag filters keep, the rows' weights, glyphs and trailing slot, and the geometry
/// of rows, section headers and the list header.
@MainActor
@Suite(.serialized)
struct SidebarListTests {
    /// A compact channel uses just its name and suffix. Reuse must still reveal the full DM and clear it again.
    @Test func compactChannelsSkipUnusedBadgesAndPreviewLabels() throws {
        let row = RoomListRowView(frame: NSRect(x: 0, y: 0, width: 310, height: 28))
        let channel = try Self.item("Studio")

        let direct = try Self.item("Rory", badge: .notify(.exact(4)), direct: true, preview: .text(UserText("Hello")))
        let images = RecordingRoomAvatars()
        let locale = Locale(identifier: "en_US_POSIX")
        row.configure(channel, density: .compact, locale: locale, avatars: images)
        row.layoutSubtreeIfNeeded()
        #expect(!row.subviews.contains { $0 is CountPillView })
        #expect(row.subviews.count { $0 is RowLabel } == 2)
        #expect(row.partFrames.glyph != nil)

        row.frame.size.height = 74

        row.configure(direct, density: .standard, locale: locale, time: "8:12 AM", avatars: images)
        row.layoutSubtreeIfNeeded()
        #expect(row.partFrames.pill != nil)
        #expect(row.partFrames.glyph == nil)
        #expect(row.subviews.contains { ($0 as? RowLabel)?.stringValue == "Hello" && !$0.isHidden })

        row.frame.size.height = 28
        row.configure(channel, density: .compact, locale: locale, avatars: images)
        row.layoutSubtreeIfNeeded()
        #expect(row.partFrames.pill == nil)
        #expect(row.partFrames.glyph != nil)
        #expect(row.subviews.compactMap { $0 as? RowLabel }.filter { !$0.isHidden }.map(\.stringValue) == ["Studio"])
    }

    /// A room `name` with the given facts.
    static func item(
        _ name: String, section: ListSection = .rooms, badge: RoomBadge = .none, direct: Bool = false, alerts: RowAlerts = .shown, tags: [RowUserTag] = [],
        standing: RoomListStanding = .member, health: SummaryHealth = .healthy, send: SendQueueState = .empty, access: RoomAccessGlyph = .closed,
        activity: Int64 = 0, preview: RoomPreview = .none
    ) throws -> RoomListItem {
        RoomListItem(
            id: try RoomId("!\(name.lowercased().replacing(" ", with: "-")):example.org"), section: section, title: .plain(UserText(name)), avatar: .none,
            preview: preview, badge: badge, directness: direct ? .direct : .notDirect, encryption: .unknown, sendQueue: send, health: health, access: access,
            alerts: alerts, userTags: tags, activity: activity,
            directMessageDate: direct || section == .serverNotices ? DirectMessageDate(preview: activity) : nil, standing: standing)
    }

    /// The user tag `u.<name>` shown as `name`, with `order`.
    static func tag(_ name: String, order: Double? = nil) -> RowUserTag {
        RowUserTag(name: TagName(wireValue: "u.\(name)"), displayName: name, order: order)
    }

    /// The section headers, room names, Add rows, links and rule of `rows`, top to bottom ("[Rooms]", "Design",
    /// "+Rooms", ">Directories", "---").
    static func outline(_ rows: [SidebarRow]) -> [String] {
        rows.map { row in
            switch row {
            case .header(let header): "[\(header.section.title)]"
            case .room(let item, _): RoomListText.title(item.title, locale: Locale(identifier: "en_US_POSIX"))
            case .add(let section): "+\(section.title)"
            case .link(let link): ">\(link.title)"
            case .divider: "---"
            }
        }
    }

    /// A room with `m.favourite` and `u.work` shows in Favourites and Work, not Rooms; a favourite that another client
    /// also gave `m.lowpriority` (DC's section is Favourites) shows in Favourites only; an untagged room in Rooms; a
    /// direct conversation tagged `u.work` in Work and not in Direct Messages; a held favourite in Rooms; a space only
    /// as an invitation; and the sections follow 3.4.3's order.
    @Test func sectionsFollowTheTagRules() throws {
        let items = [
            try Self.item("Both", section: .favourites, tags: [Self.tag("work")]),
            try Self.item("Fav Low", section: .favourites),
            try Self.item("Plain"),
            try Self.item("Ava", direct: true, tags: [Self.tag("work")]),
            try Self.item("Bob", direct: true),
            try Self.item("Held", section: .favourites, standing: .held(.removed)),
            try Self.item("Quiet", section: .lowPriority),
            try Self.item("Invite", section: .invites),
            RoomListItem(
                id: try RoomId("!space:example.org"), section: .rooms, title: .plain(UserText("Space")), avatar: .none, preview: .none, badge: .none,
                directness: .notDirect, encryption: .unknown, sendQueue: .empty, health: .healthy, kind: .space),
        ]

        let rows = SidebarLayout.rows(of: items, collapsed: [], selected: nil, filter: SidebarFilter())

        #expect(
            Self.outline(rows) == [
                "[Invitations]", "Invite", "[Starred]", "Both", "Fav Low", "[work]", "Both", "Ava", "[Rooms]", "Held", "Plain", "[Direct messages]", "Bob",
                "[Low priority]", "Quiet",
            ])
    }

    /// A collapsed section keeps its selected row (read) and its Bold rows, never a muted room's quiet unread or a read
    /// row; expanded again, it lists every row.
    @Test func collapsedSectionsKeepSelectedAndUnreadRows() throws {
        let selected = try Self.item("Selected")
        let items = [
            try Self.item("Read"), selected, try Self.item("Unread", badge: .notify(.exact(3))),
            try Self.item("Muted", badge: .notify(.exact(2)), alerts: .hidden), try Self.item("Marked", badge: .markedUnread),
        ]

        let collapsed = SidebarLayout.rows(of: items, collapsed: [.rooms], selected: selected.id, filter: SidebarFilter())
        let expanded = SidebarLayout.rows(of: items, collapsed: [], selected: selected.id, filter: SidebarFilter())

        #expect(Self.outline(collapsed) == ["[Rooms]", "Marked", "Selected", "Unread"])
        #expect(collapsed.first == .header(SidebarHeader(section: .rooms, collapsed: true, first: true, count: 5, unread: true)))
        #expect(Self.outline(expanded) == ["[Rooms]", "Marked", "Muted", "Read", "Selected", "Unread"])
    }

    /// The Unread filter keeps every unread state (a muted room's quiet unread and a marked room included), the
    /// invitations and the selected row even when it is read, and hides sections it empties.
    @Test func unreadFilterKeepsTheSelectedRow() throws {
        let selected = try Self.item("Selected")
        let items = [
            try Self.item("Invite", section: .invites), try Self.item("Read"), selected, try Self.item("Muted", badge: .quiet, alerts: .hidden),
            try Self.item("Marked", badge: .markedUnread), try Self.item("Bob", direct: true),
        ]

        let rows = SidebarLayout.rows(of: items, collapsed: [], selected: selected.id, filter: SidebarFilter(unread: true))

        #expect(Self.outline(rows) == ["[Invitations]", "Invite", "[Rooms]", "Marked", "Muted", "Selected"])
    }

    /// With `adding` (the list's find field empty), the Rooms section ends in its Add row, as Slack's Channels end in Add
    /// channels: after its last room, before the next section, and no other section has one; it goes while Rooms is
    /// collapsed or a filter is on, and with Rooms itself when no room is in it; without `adding` there is none.
    @Test func roomsEndInTheirAddRow() throws {
        let items = [
            try Self.item("Plain"), try Self.item("Design"), try Self.item("Unread", badge: .notify(.exact(1))), try Self.item("Bob", direct: true),
            try Self.item("Fav", section: .favourites), try Self.item("Quiet", section: .lowPriority),
        ]
        let noRooms = [try Self.item("Bob", direct: true)]

        let rows = SidebarLayout.rows(of: items, collapsed: [], selected: nil, filter: SidebarFilter(), adding: true)
        let collapsed = SidebarLayout.rows(of: items, collapsed: [.rooms], selected: nil, filter: SidebarFilter(), adding: true)
        let unread = SidebarLayout.rows(of: items, collapsed: [], selected: nil, filter: SidebarFilter(unread: true), adding: true)
        let direct = SidebarLayout.rows(of: noRooms, collapsed: [], selected: nil, filter: SidebarFilter(), adding: true)
        let finding = SidebarLayout.rows(of: items, collapsed: [], selected: nil, filter: SidebarFilter())

        #expect(
            Self.outline(rows) == [
                "[Starred]", "Fav", "[Rooms]", "Design", "Plain", "Unread", "+Rooms", "[Direct messages]", "Bob", "[Low priority]", "Quiet",
            ])
        #expect(Self.outline(collapsed) == ["[Starred]", "Fav", "[Rooms]", "Unread", "[Direct messages]", "Bob", "[Low priority]", "Quiet"])
        #expect(Self.outline(unread) == ["[Rooms]", "Unread"])
        #expect(Self.outline(direct) == ["[Direct messages]", "Bob"])
        #expect(!finding.contains(.add(.rooms)))
    }

    /// Rooms tagged `u.work` with orders 0.7, 0 and 0.2 and unordered ones, in the room list's order (DC's sections
    /// first: a favourite, then rooms, then Low Priority): the Work section and the Work filter read 0, 0.2, 0.7, then
    /// the unordered rooms by recent activity whatever their DC section (a Low Priority room active today above a
    /// favourite last active a week ago); the filter shows the Work section alone.
    @Test func tagFilterRowsFollowTheTagsOrder() throws {
        let items = [
            try Self.item("Week Old Favourite", section: .favourites, tags: [Self.tag("work")], activity: 1_000),
            try Self.item("Seven", tags: [Self.tag("work", order: 0.7)], activity: 9_000), try Self.item("Newer", tags: [Self.tag("work")], activity: 5_000),
            try Self.item("Zero", tags: [Self.tag("work", order: 0)]), try Self.item("Two", tags: [Self.tag("work", order: 0.2)]),
            try Self.item("Older", tags: [Self.tag("work")], activity: 2_000), try Self.item("Untagged"),
            try Self.item("Today Low", section: .lowPriority, tags: [Self.tag("work")], activity: 8_000),
        ]

        let filtered = SidebarLayout.rows(of: items, collapsed: [], selected: nil, filter: SidebarFilter(tag: "work"))
        let home = SidebarLayout.rows(of: items, collapsed: [], selected: nil, filter: SidebarFilter())

        #expect(Self.outline(filtered) == ["[work]", "Zero", "Two", "Seven", "Today Low", "Newer", "Older", "Week Old Favourite"])
        #expect(Array(Self.outline(home).drop { $0 != "[work]" }.prefix(8)) == Self.outline(filtered))
    }

    /// A held row is listed under a tag filter whose tag it carries (3.4.6), in the tag's order, and nowhere else under
    /// it; without the filter it shows only in Rooms, never in the tag's section.
    @Test func heldRowsStayUnderTheirTagsFilter() throws {
        let items = [
            try Self.item("Held Work", tags: [Self.tag("work", order: 0.1)], standing: .held(.removed)), try Self.item("Work", tags: [Self.tag("work", order: 0.5)]),
            try Self.item("Held Other", tags: [Self.tag("play")], standing: .held(.banned)),
        ]

        let filtered = SidebarLayout.rows(of: items, collapsed: [], selected: nil, filter: SidebarFilter(tag: "work"))
        let home = SidebarLayout.rows(of: items, collapsed: [], selected: nil, filter: SidebarFilter())

        #expect(Self.outline(filtered) == ["[work]", "Held Work", "Work"])
        #expect(Self.outline(home) == ["[work]", "Work", "[Rooms]", "Held Other", "Held Work"])
    }

    /// The server notices room leads Direct Messages while it has unread messages and keeps its place once read.
    @Test func serverNoticesRowLeadsDirectMessagesWhileUnread() throws {
        let unread = [try Self.item("Ava", direct: true), try Self.item("Notices", section: .serverNotices, badge: .notify(.exact(1)))]
        let read = [try Self.item("Ava", direct: true), try Self.item("Notices", section: .serverNotices)]

        let whileUnread = SidebarLayout.rows(of: unread, collapsed: [], selected: nil, filter: SidebarFilter())
        let onceRead = SidebarLayout.rows(of: read, collapsed: [], selected: nil, filter: SidebarFilter())

        #expect(Self.outline(whileUnread) == ["[Direct messages]", "Notices", "Ava"])
        #expect(Self.outline(onceRead) == ["[Direct messages]", "Ava", "Notices"])
    }

    /// A row with alerts hidden never turns Bold, whatever its counts; an unread row with alerts on does, on the selected
    /// pill as well, as Slack's selected row reads while it holds unread messages; a held row never does; selection
    /// keeps the mention count for an unread thread visible.
    /// A room shows a count pill only for mentions (C-420); a direct message would show its unread count.
    @Test func mutedRowsNeverTurnBold() throws {
        let cases: [(RoomListItem, Bool, RowNameWeight)] = [
            (try Self.item("Muted mention", badge: .highlight(.exact(2)), alerts: .hidden), false, .read),
            (try Self.item("Muted marked", badge: .markedUnread, alerts: .hidden), false, .read),
            (try Self.item("Muted selected", badge: .notify(.exact(4)), alerts: .hidden), true, .selected),
            (try Self.item("Unread", badge: .notify(.exact(4))), false, .unread),
            (try Self.item("Unread selected", badge: .notify(.exact(4))), true, .selectedUnread),
            (try Self.item("Mention selected", badge: .highlight(.exact(2))), true, .selectedUnread),
            (try Self.item("Held", badge: .notify(.exact(4)), standing: .held(.banned)), false, .read),
        ]

        let rows = cases.map { item, selected, _ in
            let row = RoomListRowView(frame: NSRect(x: 0, y: 0, width: 260, height: 28))
            row.configure(item, density: .compact, locale: Locale(identifier: "en_US_POSIX"), avatars: RecordingRoomAvatars())
            row.isSelected = selected
            row.layoutSubtreeIfNeeded()
            return row
        }
        let weights = rows.map(\.nameWeight)
        let fonts = rows.map { $0.nameFont.map { NSFontManager.shared.weight(of: $0) } }
        let counts = rows.map { $0.shownCount?.digits }

        #expect(weights == cases.map(\.2))
        #expect(fonts[2] == fonts[0] && fonts[4] == fonts[3] && fonts[5] == fonts[3] && fonts[3] != fonts[0], "\(fonts)")
        #expect(counts == ["2", nil, nil, nil, nil, "2", nil], "\(counts)")
    }

    /// A room the account asked to join (own membership `knock`) sits in Invitations after the invitations, whatever
    /// the order it arrives in (3.4.3); it is Regular with no unread mark, no count and no dot even with counts, its
    /// name followed by "Request sent" and its standard preview "Request sent", and "Request sent" spoken once.
    /// It is not unread: the Unread filter and a collapsed Invitations section leave it out and keep the invitations.
    @Test func knockedRoomsListAfterInvitations() throws {
        let locale = Locale(identifier: "en_US_POSIX")
        let knocked = try Self.item("Asked", section: .invites, badge: .notify(.exact(2)), standing: .knocked, preview: .requestSent)
        let items = [knocked, try Self.item("Newer Invite", section: .invites), try Self.item("Older Invite", section: .invites), try Self.item("Plain")]
        let row = RoomListRowView(frame: NSRect(x: 0, y: 0, width: 260, height: 64))

        let home = SidebarLayout.rows(of: items, collapsed: [], selected: nil, filter: SidebarFilter())
        let unread = SidebarLayout.rows(of: items, collapsed: [], selected: nil, filter: SidebarFilter(unread: true))
        let collapsed = SidebarLayout.rows(of: items, collapsed: [.invitations], selected: nil, filter: SidebarFilter())
        row.configure(knocked, density: .standard, locale: locale, avatars: RecordingRoomAvatars())
        row.layoutSubtreeIfNeeded()

        #expect(Self.outline(home) == ["[Invitations]", "Newer Invite", "Older Invite", "Asked", "[Rooms]", "Plain"])
        #expect(Self.outline(unread) == ["[Invitations]", "Newer Invite", "Older Invite"])
        #expect(Self.outline(collapsed) == ["[Invitations]", "Newer Invite", "Older Invite", "[Rooms]", "Plain"])
        #expect(row.nameWeight == .read && row.trailingDot == nil && row.partFrames.pill == nil)
        #expect(RoomListText.suffix(of: knocked) == "Request sent")
        #expect(row.previewLineFrames.map(\.text) == ["Request sent"])
        #expect(RoomListText.accessibilityLabel(of: knocked, locale: locale).components(separatedBy: "Request sent").count == 2)
    }

    /// Bold means unread with alerts on (3.4.4, 3.5.3): a notification or highlight count above 0, or marked unread.
    /// A quiet unread (new messages that do not notify) is Regular and a collapsed section leaves it out, as the rail's
    /// counts do; the Unread filter still lists it.
    @Test func quietUnreadRowsAreRegular() throws {
        let quiet = try Self.item("Quiet", badge: .quiet)
        let items = [quiet, try Self.item("Counted", badge: .notify(.exact(1))), try Self.item("Read")]
        let row = RoomListRowView(frame: NSRect(x: 0, y: 0, width: 260, height: 28))

        row.configure(quiet, density: .compact, locale: Locale(identifier: "en_US_POSIX"), avatars: RecordingRoomAvatars())
        let collapsed = SidebarLayout.rows(of: items, collapsed: [.rooms], selected: nil, filter: SidebarFilter())
        let unread = SidebarLayout.rows(of: items, collapsed: [], selected: nil, filter: SidebarFilter(unread: true))

        #expect(row.nameWeight == .read)
        #expect(Self.outline(collapsed) == ["[Rooms]", "Counted"])
        #expect(Self.outline(unread) == ["[Rooms]", "Counted", "Quiet"])
    }

    /// A section header is a disclosure VoiceOver can press: the press collapses or expands its section, as a click
    /// does (3.4.10). The space button takes keyboard focus, and Space or Return opens its menu; a menu with nothing to
    /// show is never opened.
    @Test func sectionHeadersAndSpaceButtonAnswerVoiceOverAndKeys() throws {
        let header = SidebarSectionHeaderView(frame: NSRect(x: 0, y: 0, width: 260, height: 28))
        header.configure(SidebarHeader(section: .favourites, collapsed: false, first: true, count: 2))
        var toggled: [SidebarSectionID] = []
        header.onToggle = { toggled.append($0) }
        let button = ListScopeButton(frame: NSRect(x: 0, y: 0, width: 120, height: 24))
        var asked = 0
        let hidden = NSMenuItem(title: "Browse", action: nil, keyEquivalent: "")
        hidden.isHidden = true
        let empty = NSMenu()
        empty.addItem(hidden)
        button.scopeMenu = {
            asked += 1
            return empty
        }
        let space = try #require(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, characters: " ",
                charactersIgnoringModifiers: " ", isARepeat: false, keyCode: 49))

        let pressed = header.pressTarget.accessibilityPerformPress()
        button.keyDown(with: space)
        let opened = button.accessibilityPerformPress()

        #expect(pressed && toggled == [.favourites])
        #expect(header.pressTarget.accessibilityRole() == .disclosureTriangle && !header.isAccessibilityElement())
        #expect(button.acceptsFirstResponder)
        #expect(asked == 2 && !opened)
    }

    /// C34: a muted or held row draws everything but its count pill at `listMuted`, and at full opacity while selected;
    /// the row view itself never fades, so the selection pill keeps its colour. A muted mention's "@ 2" pill stays
    /// opaque even while the row is selected. A row with alerts on draws at
    /// full opacity.
    /// A mention: rooms show no count pill for plain unread messages (C-420).
    @Test func mutedRowsDimEverythingButThePillUnlessSelected() throws {
        let muted = CGFloat(FabricTheme.current.listMuted.value(in: .light))
        let cases: [(RoomListItem, Bool, CGFloat, CGFloat?)] = [
            (try Self.item("Muted mention", badge: .highlight(.exact(2)), alerts: .hidden), false, muted, 1),
            (try Self.item("Muted read", alerts: .hidden), false, muted, nil),
            (try Self.item("Muted selected", badge: .highlight(.exact(2)), alerts: .hidden), true, 1, 1),
            (try Self.item("Held", standing: .held(.removed)), false, muted, nil),
            (try Self.item("Held selected", standing: .held(.removed)), true, 1, nil),
            (try Self.item("Plain", badge: .highlight(.exact(3))), false, 1, 1),
        ]

        let drawn = cases.map { item, selected, _, _ in
            let row = RoomListRowView(frame: NSRect(x: 0, y: 0, width: 260, height: 28))
            row.appearance = NSAppearance(named: .aqua)
            row.configure(item, density: .compact, locale: Locale(identifier: "en_US_POSIX"), avatars: RecordingRoomAvatars())
            row.isSelected = selected
            return (row.alphaValue, row.partOpacity.parts, row.partOpacity.pill)
        }

        #expect(drawn.map(\.0) == Array(repeating: 1, count: cases.count))
        #expect(drawn.map(\.1) == cases.map(\.2))
        #expect(drawn.map(\.2) == cases.map(\.3))
    }

    /// The capsule shows "↓" while a row with a mention lies below the visible rows (whatever lies above), "↑" while
    /// they all lie above, and nothing while every one is in view or there is none; a click goes to the nearest.
    @Test func unreadMentionsCapsuleShowsOnlyWhileMentionsAreOutOfView() {
        let visible = 10..<20

        let below = UnreadMentionsDirection.of(mentionRows: [2, 15, 30, 25], visible: visible)
        let above = UnreadMentionsDirection.of(mentionRows: [2, 7, 12], visible: visible)
        let inView = UnreadMentionsDirection.of(mentionRows: [10, 19], visible: visible)
        let none = UnreadMentionsDirection.of(mentionRows: [], visible: visible)

        #expect(below == .below && below?.nearest(of: [2, 15, 30, 25], visible: visible) == 25)
        #expect(above == .above && above?.nearest(of: [2, 7, 12], visible: visible) == 7)
        #expect(inView == nil)
        #expect(none == nil)
    }

    /// A row with alerts hidden shows its mention count and otherwise no mark in its trailing slot, never its
    /// notification count and never a dot. The mute mark keeps the same trailing position with or without a count.
    /// A row with alerts on shows its count and no `bell.slash`; an invitation its dot. Every count,
    /// a mention's too, is plain digits with no "@", as Slack's sidebar badges (owner-01, owner-02, sidebar/008, 041).
    @Test func mutedRowShowsMentionsAndAlignsItsBellWithOtherMutedRows() throws {
        let cases = [
            try Self.item("Muted mention", badge: .highlight(.exact(2)), alerts: .hidden),
            try Self.item("Muted count", badge: .notify(.exact(5)), alerts: .hidden),
            try Self.item("Count", badge: .notify(.exact(5))),
            try Self.item("Invite", section: .invites),
            try Self.item("Mention", badge: .highlight(.exact(1))),
            try Self.item("Direct count", badge: .notify(.exact(5)), direct: true),
        ]

        let marks = cases.map { item in
            let row = RoomListRowView(frame: NSRect(x: 0, y: 0, width: 260, height: 28))
            row.configure(item, density: .compact, locale: Locale(identifier: "en_US_POSIX"), avatars: RecordingRoomAvatars())
            row.layoutSubtreeIfNeeded()
            return (row.partFrames.pill != nil, row.trailingDot, row.muteMarkFrame?.maxX, row.shownCount)
        }
        let standardBells = cases.prefix(2).compactMap { item in
            let row = RoomListRowView(frame: NSRect(x: 0, y: 0, width: 260, height: 73))
            row.configure(item, density: .standard, locale: Locale(identifier: "en_US_POSIX"), avatars: RecordingRoomAvatars())
            row.layoutSubtreeIfNeeded()
            return row.muteMarkFrame?.maxX
        }

        #expect(marks.map(\.0) == [true, false, false, false, true, true])
        #expect(marks.map { $0.3?.digits } == ["2", nil, nil, nil, "1", "5"])
        #expect(marks.map { $0.3?.at } == [false, nil, nil, nil, false, false])
        #expect(marks.map(\.1) == [nil, nil, nil, .invitation, nil, nil])
        #expect(marks.map { $0.2 == nil } == [false, false, true, true, true, true])
        #expect(marks.compactMap(\.2) == [244, 244])
        #expect(standardBells == [244, 244])
    }

    /// Only public rooms and invitations without a known rule use the hash.
    @Test func rowGlyphFollowsTheJoinRule() {
        let rules: [JoinRuleReading] = [
            .rule("public"), .rule("restricted"), .notKnown, .rule("invite"), .rule("knock"), .rule("knock_restricted"), .rule("private"),
            .rule("org.example.custom"), .absent,
        ]

        let glyphs = rules.map(RoomAccessGlyph.init(joinRule:))

        #expect(glyphs == [.open, .closed, .open, .closed, .closed, .closed, .closed, .closed, .closed])
    }

    /// A row with every trailing glyph keeps them in slot order (degraded, not delivered) at 260 and 200 pt, neither
    /// ever dropping, before the count. The compact row's `bell.slash` goes at the trailing edge.
    @Test func trailingSlotKeepsItsOrderAndDropsByPriority() throws {
        let item = try Self.item("Everything", badge: .highlight(.exact(3)), alerts: .hidden, health: .degraded, send: .failed)

        let shown = [CGFloat(260), 200].map { width in
            let row = RoomListRowView(frame: NSRect(x: 0, y: 0, width: width, height: 28))
            row.configure(item, density: .compact, locale: Locale(identifier: "en_US_POSIX"), avatars: RecordingRoomAvatars())
            row.layoutSubtreeIfNeeded()
            return row.partFrames.trailing.count
        }
        let row = RoomListRowView(frame: NSRect(x: 0, y: 0, width: 260, height: 28))
        row.configure(item, density: .compact, locale: Locale(identifier: "en_US_POSIX"), avatars: RecordingRoomAvatars())
        row.layoutSubtreeIfNeeded()
        let frames = row.partFrames
        let bell = try #require(row.muteMarkFrame)

        #expect(row.trailingMarks == [.degraded, .notDelivered])
        #expect(shown == [2, 2])
        #expect(frames.trailing.map(\.minX) == frames.trailing.map(\.minX).sorted())
        #expect((frames.trailing.last?.maxX ?? 0) < (frames.pill?.minX ?? 0))
        #expect(bell.minX > (frames.pill?.maxX ?? 0) && bell.maxX == 244)
    }

    /// C34's compact row at 260 pt, Slack's: the selection pill inset 8 pt with radius 6 over the row's full 28 pt, the
    /// glyph centred in the 16 pt column from x 32, the name's text 8 pt after it at x 56 (its label's 2 pt cell padding
    /// before it), the 18 pt count pill ending 16 pt from the trailing edge; a direct conversation's 16 pt avatar in the
    /// same column. C33's header, in light as in dark: the caret centred at x 24, the name's text at x 40, 28 pt tall, 38
    /// with the gap above. C32's header: 50 pt, the name's text at x 16, New Message ending 8 pt from the trailing edge
    /// with Filter 6 pt before it, 28 x 28 pt each. The standard row with no preview: 68 pt, its 36 pt avatar at (16, 16)
    /// and its name and count centred on the avatar; 74 pt with one preview line.
    @Test func sidebarRowGeometryMatchesSpec() throws {
        let locale = Locale(identifier: "en_US_POSIX")
        let room = RoomListRowView(frame: NSRect(x: 0, y: 0, width: 260, height: 28))
        let direct = RoomListRowView(frame: NSRect(x: 0, y: 0, width: 260, height: 28))
        let section = SidebarSectionHeaderView(frame: NSRect(x: 0, y: 0, width: 260, height: 38))
        let header = ListHeaderView(frame: NSRect(x: 0, y: 0, width: 260, height: 50))
        let standard = RoomListRowView(frame: NSRect(x: 0, y: 0, width: 260, height: 68))

        standard.configure(try Self.item("Weekend Climbing", badge: .highlight(.exact(1))), density: .standard, locale: locale, time: "9:12 AM", avatars: RecordingRoomAvatars())
        standard.layoutSubtreeIfNeeded()
        room.configure(try Self.item("Design", badge: .highlight(.exact(2))), density: .compact, locale: locale, avatars: RecordingRoomAvatars())
        direct.configure(try Self.item("Ava", direct: true), density: .compact, locale: locale, avatars: RecordingRoomAvatars())
        section.appearance = NSAppearance(named: .darkAqua)
        section.configure(SidebarHeader(section: .rooms, collapsed: false, first: false, count: 3))
        header.show(ListHeaderContent(title: "Home", topic: nil, filter: nil))
        for view in [room, direct, section, header] as [NSView] {
            view.layoutSubtreeIfNeeded()
        }
        let frames = room.partFrames
        let glyph = try #require(frames.glyph)
        let pill = try #require(frames.pill)
        let avatar = try #require(direct.partFrames.avatar)

        #expect(RoomListDensity.compact.rowHeight() == 28)
        #expect(frames.selection == NSRect(x: 8, y: 0, width: 244, height: 28))
        #expect(abs(glyph.midX - 40) <= 0.5)
        #expect(abs(frames.name.minX + 2 - 56) <= 0.5)
        #expect(abs(pill.maxX - 244) <= 0.5 && pill.height == 18)
        #expect(abs(avatar.midX - 40) <= 0.5 && avatar.width == 16)
        #expect(SidebarSectionHeaderView.height(first: true) == 28 && SidebarSectionHeaderView.height(first: false) == 38)
        #expect(abs(section.chevronFrame.midX - 24) <= 0.5)
        #expect(abs(section.titleFrame.minX + 2 - 40) <= 0.5)
        #expect(header.height == 50)
        #expect(abs(header.titleFrame.minX + 2 - 16) <= 0.5)
        #expect(header.newMessage.frame == NSRect(x: 224, y: header.newMessage.frame.minY, width: 28, height: 28))
        #expect(header.filter.frame.maxX == header.newMessage.frame.minX - 6)
        #expect(room.pillRadius == 6)
        #expect(RoomListDensity.standard.rowHeight() == 68 && RoomListDensity.standard.rowHeight(previewLines: 1) == 74)
        #expect(standard.partFrames.selection == NSRect(x: 0, y: 0, width: 260, height: 68))
        #expect(standard.pillRadius == 0)
        #expect(standard.separatorRect == NSRect(x: 0, y: 67, width: 260, height: 1) && room.separatorRect == nil)
        #expect(standard.partFrames.avatar == NSRect(x: 16, y: 16, width: 36, height: 36))
        #expect(abs(standard.partFrames.name.minX + 2 - 60) <= 0.5 && abs(standard.partFrames.name.midY - 34) <= 1)
        #expect(abs((standard.partFrames.pill?.maxX ?? 0) - 244) <= 0.5 && abs((standard.partFrames.pill?.midY ?? 0) - 34) <= 1)
    }

    /// In a right-to-left language the list pane mirrors (DESIGN.md 3.0, 3.3.3): at 260 pt the compact row's glyph is
    /// centred 40 pt from the right edge with the name's text ending 56 pt from it and the count pill starting 16 pt from
    /// the left edge; the standard row's avatar ends 16 pt from the right edge; the section header's caret is centred 24 pt
    /// from the right edge with its name ending 40 pt from it, in light as in dark, a collapsed caret pointing left, toward
    /// the name; the list header's name ends 16 pt from the right edge with its chevron after it to the left, and New
    /// Message starts 8 pt from the left edge with Filter 6 pt after it.
    @Test func sidebarMirrorsForRightToLeft() throws {
        let locale = Locale(identifier: "en_US_POSIX")
        let room = RoomListRowView(frame: NSRect(x: 0, y: 0, width: 260, height: 28))
        let standard = RoomListRowView(frame: NSRect(x: 0, y: 0, width: 260, height: 68))
        let section = SidebarSectionHeaderView(frame: NSRect(x: 0, y: 0, width: 260, height: 28))
        let lightSection = SidebarSectionHeaderView(frame: NSRect(x: 0, y: 0, width: 260, height: 28))
        let header = ListHeaderView(frame: NSRect(x: 0, y: 0, width: 260, height: 50))
        section.appearance = NSAppearance(named: .darkAqua)
        lightSection.appearance = NSAppearance(named: .aqua)
        for view in [room, standard, section, lightSection, header] as [NSView] {
            view.userInterfaceLayoutDirection = .rightToLeft
        }

        room.configure(try Self.item("Design", badge: .highlight(.exact(2))), density: .compact, locale: locale, avatars: RecordingRoomAvatars())
        standard.configure(try Self.item("Weekend Climbing", badge: .highlight(.exact(1))), density: .standard, locale: locale, time: "9:12 AM", avatars: RecordingRoomAvatars())
        section.configure(SidebarHeader(section: .lowPriority, collapsed: true, first: true, count: 3))
        lightSection.configure(SidebarHeader(section: .lowPriority, collapsed: true, first: true, count: 3))
        header.show(ListHeaderContent(title: "example.org", topic: nil, filter: nil))
        for view in [room, standard, section, lightSection, header] as [NSView] {
            view.layoutSubtreeIfNeeded()
        }
        let frames = room.partFrames
        let glyph = try #require(frames.glyph)
        let pill = try #require(frames.pill)
        let avatar = try #require(standard.partFrames.avatar)
        let caret = try Self.caretSides(of: section)

        #expect(abs(glyph.midX - (260 - 40)) <= 0.5, "\(glyph)")
        #expect(abs(frames.name.maxX - 2 - (260 - 56)) <= 0.5, "\(frames.name)")
        #expect(abs(pill.minX - 16) <= 0.5, "\(pill)")
        #expect(frames.selection == NSRect(x: 8, y: 0, width: 244, height: 28))
        #expect(avatar == NSRect(x: 260 - 16 - 36, y: 16, width: 36, height: 36))
        #expect(abs(standard.partFrames.name.maxX - 2 - (260 - 60)) <= 0.5, "\(standard.partFrames.name)")
        #expect(abs((standard.partFrames.pill?.minX ?? 0) - 16) <= 0.5)
        #expect(abs(section.chevronFrame.midX - (260 - 24)) <= 0.5, "\(section.chevronFrame)")
        #expect(abs(section.titleFrame.maxX - 2 - (260 - 40)) <= 0.5, "\(section.titleFrame)")
        #expect(section.caretPointsAhead && caret == .pointsLeft, "\(caret)")
        #expect(abs(lightSection.chevronFrame.midX - (260 - 24)) <= 0.5, "\(lightSection.chevronFrame)")
        #expect(abs(lightSection.titleFrame.maxX - 2 - (260 - 40)) <= 0.5, "\(lightSection.titleFrame)")
        #expect(abs(header.titleFrame.maxX - 2 - (260 - 16)) <= 0.5, "\(header.titleFrame)")
        #expect(header.chevronFrame.maxX < header.titleFrame.minX, "\(header.chevronFrame) \(header.titleFrame)")
        #expect(header.newMessage.frame.minX == 8, "\(header.newMessage.frame)")
        #expect(header.filter.frame.minX == header.newMessage.frame.maxX + 6, "\(header.filter.frame)")
    }

    /// Which way `section`'s caret points, from its ink drawn at 2x on the list pane: a triangle pointing left has its
    /// tallest column, its base, in its right half.
    static func caretSides(of section: SidebarSectionHeaderView) throws -> CaretPoint {
        let background = SRGBValue(hex: 0x3F0E40)
        let host = SurfaceHost(colour: background, size: section.bounds.size)
        host.appearance = NSAppearance(named: .aqua)
        host.addSubview(section)
        defer { section.removeFromSuperview() }
        let grid = try PixelGrid(ComponentGallery.bitmap(of: host))
        let caret = section.chevronFrame
        let columns = Int(caret.minX * 2)..<Int(caret.maxX * 2)
        let rows = Int(caret.minY * 2)..<Int(caret.maxY * 2)
        let heights = columns.map { column in rows.filter { grid[x: column, y: $0].deltaE(to: background) > 20 }.count }
        let tallest = try #require(heights.indices.max { heights[$0] < heights[$1] })
        let firstInk = try #require(heights.firstIndex { $0 > 0 })
        let lastInk = try #require(heights.lastIndex { $0 > 0 })
        return tallest > (firstInk + lastInk) / 2 ? .pointsLeft : .pointsRight
    }

    /// Which way a collapsed section's caret points.
    enum CaretPoint {
        /// Left: its base on the right.
        case pointsLeft
        /// Right: its base on the left.
        case pointsRight
    }

    /// Slack's section headers (sidebar/039, sidebar/046, the owner's dark capture): an expanded section's caret points
    /// down and its name reads 15 pt Regular in `listText`, the read rows' colour; a collapsed section's caret points
    /// right, and while it holds an unread row its name reads Bold in `listTextUnread`; a collapsed section with no
    /// unread row stays Regular. The rows a section lists decide whether it is unread.
    @Test func sectionHeadersTakeSlacksCaretAndWeights() throws {
        let unread = try Self.item("Design", badge: .notify(.exact(2)))
        let quiet = try Self.item("Glass")
        let collapsedRows = SidebarLayout.rows(of: [unread, quiet], collapsed: [.rooms], selected: nil, filter: SidebarFilter())
        let quietRows = SidebarLayout.rows(of: [quiet], collapsed: [.rooms], selected: nil, filter: SidebarFilter())
        let headers = [
            SidebarHeader(section: .rooms, collapsed: false, first: true, count: 2, unread: true),
            try #require(collapsedRows.first.flatMap { if case .header(let header) = $0 { header } else { nil } }),
            try #require(quietRows.first.flatMap { if case .header(let header) = $0 { header } else { nil } }),
        ]

        let views = headers.map { header in
            let view = SidebarSectionHeaderView(frame: NSRect(x: 0, y: 0, width: 260, height: 28))
            view.appearance = NSAppearance(named: .darkAqua)
            view.configure(header)
            view.layoutSubtreeIfNeeded()
            return view
        }
        let text = FabricColor.resolved(.listText, in: .dark).color
        let bright = FabricColor.resolved(.listTextUnread, in: .dark).color
        let regular = FabricFont.font(.listRow, list: .medium)
        let bold = FabricFont.font(.listSection, list: .medium)

        #expect(views.map(\.caretPointsAhead) == [false, true, true])
        #expect(views.map { $0.titleFont?.pointSize } == [15, 15, 15])
        #expect(views.map(\.titleFont) == [regular, bold, regular])
        #expect(views.map { $0.titleColor == bright } == [false, true, false])
        #expect(views[0].titleColor == text && views[2].titleColor == text)
    }

    /// A latest membership change or call reads in the row's preview as its transcript row says it (DESIGN.md 3.4.4):
    /// the account's own user as "You", anyone else by name, a call by its media.
    @Test func latestEventLinesReadAsTheTranscriptSaysThem() {
        let lines: [LatestEventLine] = [
            .joined(.you), .left(.you), .invited(.named(UserText("Ben Ortiz"))), .callStarted(.named(UserText("Ava Chen")), video: true),
            .callStarted(.you, video: false),
        ]

        let previews = lines.map { RoomListText.preview(.event($0)) }

        #expect(
            previews == [
                "\u{2068}You\u{2069} joined", "\u{2068}You\u{2069} left", "\u{2068}Ben Ortiz\u{2069} was invited",
                "\u{2068}Ava Chen\u{2069} started a video call", "\u{2068}You\u{2069} started a call",
            ])
    }

    /// The section headers take one treatment in light and dark (DESIGN.md 3.4.3, C33; F01 of the W14.15 review), as
    /// Slack's headings: at rest the rooms section shows Slack's Channels icon centred at x 24 and no caret; hovered and
    /// holding the keyboard cursor, the caret shows there in its place; a section without an icon (Low priority) shows
    /// its caret at rest. In every state the name's text starts at x 40 in 15 pt Regular `listText`, and a collapsed
    /// section holding an unread row reads Bold in `listTextUnread`. Only the colours are the appearance's own. The room
    /// list's tracker decides which header shows its hover; here the look is set directly.
    @Test func sectionHeadersLookTheSameInLightAndDark() throws {
        let make = { (header: SidebarHeader, name: NSAppearance.Name) -> SidebarSectionHeaderView in
            let view = SidebarSectionHeaderView(frame: NSRect(x: 0, y: 0, width: 260, height: 28))
            view.appearance = NSAppearance(named: name)
            view.configure(header)
            view.layoutSubtreeIfNeeded()
            return view
        }
        let expanded = SidebarHeader(section: .rooms, collapsed: false, first: true, count: 2)
        let collapsedUnread = SidebarHeader(section: .rooms, collapsed: true, first: true, count: 2, unread: true)
        let withoutIcon = SidebarHeader(section: .lowPriority, collapsed: false, first: true, count: 2)
        let regular = FabricFont.font(.listRow, list: .medium)
        let bold = FabricFont.font(.listSection, list: .medium)

        var drawn: [(DesignAppearance, look: [HeaderLook], unread: HeaderLook, plain: HeaderLook)] = []
        for (name, design) in [(NSAppearance.Name.aqua, DesignAppearance.light), (.darkAqua, .dark)] {
            let view = make(expanded, name)
            let atRest = HeaderLook(view)
            view.showHover(true)
            view.layoutSubtreeIfNeeded()
            let hovered = HeaderLook(view)
            view.showHover(false)
            view.keyboardFocused = true
            view.layoutSubtreeIfNeeded()
            let focused = HeaderLook(view)
            drawn.append((design, [atRest, hovered, focused], HeaderLook(make(collapsedUnread, name)), HeaderLook(make(withoutIcon, name))))
        }

        for (design, looks, unread, plain) in drawn {
            #expect(looks[0].icon && !looks[0].caret && abs(looks[0].iconMidX - 24) <= 0.5, "\(design): \(looks[0])")
            for look in looks.dropFirst() {
                #expect(look.caret && !look.icon && abs(look.caretMidX - 24) <= 0.5, "\(design): \(look)")
            }
            for look in looks {
                #expect(abs(look.titleMinX + 2 - 40) <= 0.5, "\(design): \(look)")
                #expect(look.font == regular, "\(design): \(look)")
                #expect(look.colour == FabricColor.resolved(.listText, in: design).color, "\(design): \(look)")
            }
            #expect(unread.icon && !unread.caret && unread.font == bold, "\(design): \(unread)")
            #expect(unread.colour == FabricColor.resolved(.listTextUnread, in: design).color, "\(design): \(unread)")
            #expect(plain.caret && !plain.icon && abs(plain.caretMidX - 24) <= 0.5, "\(design): \(plain)")
        }
        #expect(drawn[0].look.map(\.geometry) == drawn[1].look.map(\.geometry))
    }

    /// What a section header draws (tests): whether its caret and its icon show and where, the name's start, font and
    /// colour.
    struct HeaderLook: CustomStringConvertible {
        let caret: Bool
        let caretMidX: CGFloat
        let icon: Bool
        let iconMidX: CGFloat
        let titleMinX: CGFloat
        let font: NSFont?
        let colour: NSColor?

        @MainActor init(_ view: SidebarSectionHeaderView) {
            caret = view.caretShown
            caretMidX = view.chevronFrame.midX
            icon = view.iconShown
            iconMidX = view.iconFrame.midX
            titleMinX = view.titleFrame.minX
            font = view.titleFont
            colour = view.titleColor
        }

        /// Everything but the colour, which is the appearance's own.
        var geometry: [String] {
            ["\(caret)", "\(caretMidX)", "\(icon)", "\(iconMidX)", "\(titleMinX)", font?.fontName ?? "none", "\(font?.pointSize ?? 0)"]
        }

        var description: String {
            "caret \(caret) at \(caretMidX), icon \(icon) at \(iconMidX), name at \(titleMinX) in \(font?.fontName ?? "none") \(font?.pointSize ?? 0)"
        }
    }

    /// Slack's section headings under the pointer (the reference Slack at 1302 pt, `p-channel_sidebar__section_heading`):
    /// the rooms heading shows +, Browse and More actions, 20 pt boxes 4 pt apart, the last ending 8 pt inside the 4 pt plate,
    /// itself 8 pt inside the row, centred on the 28 pt face below the gap; the name narrows to end at the first button.
    /// Direct messages show New Message and More actions; favourites show More actions only while the section has a
    /// menu; none show at rest. A point on a button reaches the button, and the list lets it take the press, so a click
    /// there never folds the section; elsewhere the header takes it. Each section with an icon has Slack's: Channels,
    /// Direct messages, Starred.
    @Test func sectionHeadingsShowSlacksButtonsUnderThePointer() throws {
        let make = { (section: SidebarSectionID, menu: Bool) -> SidebarSectionHeaderView in
            let view = SidebarSectionHeaderView(frame: NSRect(x: 0, y: 0, width: 260, height: 38))
            view.appearance = NSAppearance(named: .darkAqua)
            view.configure(SidebarHeader(section: section, collapsed: false, first: false, count: 2))
            view.sectionMenu = { _ in menu ? NSMenu() : nil }
            view.layoutSubtreeIfNeeded()
            return view
        }
        let rooms = make(.rooms, true)
        let direct = make(.directMessages, true)
        let starred = make(.favourites, true)
        let quiet = make(.favourites, false)
        let table = RoomListTableView(identifier: "test")
        let press = try #require(
            NSEvent.mouseEvent(
                with: .leftMouseDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0,
                clickCount: 1, pressure: 1))

        let atRest = rooms.shownButtons.count
        for view in [rooms, direct, starred, quiet] {
            view.showHover(true)
            view.layoutSubtreeIfNeeded()
        }
        let buttons = rooms.shownButtons
        let add = try #require(buttons.first)
        let more = try #require(buttons.last)
        let onAdd = rooms.hitTest(NSPoint(x: add.frame.midX, y: add.frame.midY))
        let onName = rooms.hitTest(NSPoint(x: rooms.titleFrame.midX, y: rooms.titleFrame.midY))
        let plate = try #require(rooms.plate)

        #expect(atRest == 0)
        try #require(buttons.count == 3)
        #expect(buttons[1].frame == NSRect(x: 200, y: 14, width: 20, height: 20))
        #expect(more.frame == NSRect(x: 224, y: 14, width: 20, height: 20), "\(more.frame)")
        #expect(add.frame == NSRect(x: 176, y: 14, width: 20, height: 20), "\(add.frame)")
        #expect(plate.fillRect == NSRect(x: 8, y: 10, width: 244, height: 28) && plate.radius == 4)
        #expect(rooms.titleFrame.maxX <= add.frame.minX, "\(rooms.titleFrame)")
        #expect(direct.shownButtons.count == 2 && direct.shownButtons.first?.toolTip == L10n.menuNewMessage())
        #expect(add.toolTip == L10n.sidebarSectionNewRoom() && more.toolTip == L10n.sidebarSectionMoreActions())
        #expect(starred.shownButtons.map(\.frame) == [NSRect(x: 224, y: 14, width: 20, height: 20)])
        #expect(quiet.shownButtons.isEmpty)
        #expect(onAdd === add && onName === rooms)
        #expect(table.validateProposedFirstResponder(add, for: press))
        #expect([rooms, direct, starred].map(\.iconGlyph) == [.channelSection, .directMessagesSection, .starSection])
        #expect(make(.lowPriority, false).iconGlyph == nil)
    }

    /// A one-to-one direct conversation's avatar shows its person's presence as Slack's DM rows do (owner-02, sidebar/036
    /// and 056): online fills; unavailable and offline ring, as Slack rings everyone who is not active; never received
    /// draws nothing; a room row takes no presence. On the 16 pt row avatar the 5.5 pt mark's centre sits 0.8 pt inside
    /// the trailing edge and 3.2 pt above the foot, where Slack's sits; the dot is the list's green and the ring the row's
    /// text colour, as Slack's grey ring.
    @Test func directRowsShowTheirPersonsPresence() throws {
        let direct = try Self.item("Ava", direct: true)
        let room = try Self.item("Design")
        let sources: [PresenceSource?] = [.person(.online), .person(.unavailable), .person(.offline), .person(nil), nil]

        let rows = sources.map { source in
            let row = RoomListRowView(frame: NSRect(x: 0, y: 0, width: 260, height: 28))
            row.configure(direct, density: .compact, locale: Locale(identifier: "en_US_POSIX"), avatars: RecordingRoomAvatars(), presence: source)
            return row
        }
        let marks = rows.map(\.avatarMark)
        let appearance = DesignAppearance(rows[0].effectiveAppearance, contrast: .standard)
        let roomRow = RoomListRowView(frame: NSRect(x: 0, y: 0, width: 260, height: 28))
        roomRow.configure(room, density: .compact, locale: Locale(identifier: "en_US_POSIX"), avatars: RecordingRoomAvatars(), presence: .person(.online))
        let later = RoomListRowView(frame: NSRect(x: 0, y: 0, width: 260, height: 28))
        later.configure(direct, density: .compact, locale: Locale(identifier: "en_US_POSIX"), avatars: RecordingRoomAvatars())
        later.showPresence(.person(.online))

        #expect(marks == [.presence(.online), .presence(.away), .presence(.away), .none, .none])
        #expect(roomRow.avatarMark == .none)
        #expect(later.avatarMark == .presence(.online))
        #expect(later.presenceFrame == CGRect(x: (16 - 16 * 0.05) - 5.5 / 2, y: 16 * 0.2 - 5.5 / 2, width: 5.5, height: 5.5))
        #expect(rows[0].presenceColour == FabricColor.resolved(.listPresence, in: appearance).color.cgColor)
        #expect(rows[2].presenceColour == FabricColor.resolved(.listText, in: appearance).color.cgColor)
    }

    /// A standard row's preview wraps onto its second line (C34: word wrapping with the last visible line truncated;
    /// a truncating break mode would force one line), and a short preview takes one line.
    @Test func standardRowPreviewWrapsToTwoLines() throws {
        let locale = Locale(identifier: "en_US_POSIX")
        let long = try Self.item("Bob Martinez", direct: true, preview: .text(UserText("Sounds good, talk soon, and bring the extra rope for the second pitch")))
        let short = try Self.item("Ava", direct: true, preview: .text(UserText("Hi")))

        let lines = [long, short].map { item in
            let row = RoomListRowView(frame: NSRect(x: 0, y: 0, width: 260, height: StandardRowGeometry.height(previewLines: 2)))
            row.configure(item, density: .standard, locale: locale, time: "9:12 AM", avatars: RecordingRoomAvatars())
            row.layoutSubtreeIfNeeded()
            return row.previewLines
        }

        #expect(lines == [2, 1])
    }

    /// The standard row is Slack's list with previews (sidebar/009): the count sits on the name's line at the trailing
    /// end with the time before it, the name wrapping short of them, and both preview lines, on Slack's 22.5 pt lines
    /// under the name's two, run across the row to 16 pt from its
    /// trailing edge (their labels' 2 pt cell padding past it); with no slot, a preview that fits takes one line. Every
    /// name reads Bold, an unread one Black, as Slack's list names its conversations.
    @Test func standardRowPreviewSecondLineRunsToTheTrailingEdge() throws {
        let locale = Locale(identifier: "en_US_POSIX")
        let text = "Sam: bring the extra rope for the second pitch, and the long slings too"
        let counted = try Self.item("Weekend Climbing", badge: .highlight(.exact(3)), preview: .text(UserText(text)))
        let quiet = try Self.item("Bob Martinez", direct: true, preview: .text(UserText("Sounds good, talk soon")))

        let rows = [counted, quiet].map { item in
            let row = RoomListRowView(frame: NSRect(x: 0, y: 0, width: 260, height: StandardRowGeometry.height(previewLines: 2, nameLines: 2)))
            row.configure(item, density: .standard, locale: locale, time: "9:12 AM", avatars: RecordingRoomAvatars())
            row.layoutSubtreeIfNeeded()
            return row
        }
        let lines = rows[0].previewLineFrames
        let pill = try #require(rows[0].partFrames.pill)
        let time = rows[0].timeFrame

        #expect(lines.count == 2)
        #expect(rows[0].nameLines == ["Weekend", "Climbing"])
        #expect(lines.map(\.frame.midY) == [68.25, 90.75])
        #expect(lines.allSatisfy { $0.frame.maxX == 260 - 16 + 2 })
        #expect(abs(pill.midY - rows[0].partFrames.name.midY) <= 1 && pill.maxX == 260 - 16)
        #expect(time.maxX <= pill.minX && abs(time.midY - pill.midY) <= 2)
        #expect(lines.map(\.text).joined(separator: " ") == text)
        #expect(rows[1].previewLineFrames.map(\.text) == ["Sounds good, talk soon"])
        #expect(rows.map(\.nameFont) == [FabricFont.font(.listRowUnread, list: .medium), FabricFont.font(.listSection, list: .medium)])
    }

    /// A standard row's name wraps by word onto further 22.5 pt lines short of the time, which keeps its place on the
    /// first line, and the preview moves down under it, as Slack's 360 pt DMs peek wraps "Adam Simmons, Shambu Pujar"
    /// beside "January 28th" (audit/dms-history); the list measures the name's lines with the preview's, so the row is
    /// as tall as both.
    @Test func standardRowNameWrapsAndTheRowGrows() throws {
        let locale = Locale(identifier: "en_US_POSIX")
        let group = try Self.item("Adam Simmons, Shambu Pujar", direct: true, preview: .text(UserText("Thanks, see you then")))
        let time = "January 28th"
        let width = StandardRowGeometry.previewWidth(rowWidth: 360, trailingInset: 16)
        var cache = RowHeightCache()

        let counts = PreviewLineCounts(measuring: [SidebarRow.room(group, in: .rooms)], density: .standard, width: width) { item in
            StandardRowName.lines(of: item, title: RoomListText.title(item.title, locale: locale), time: time, width: width, listSize: .medium)
        }
        let nameLines = try #require(counts.nameLines(of: group.id))
        let height = cache.height(of: .room, density: .standard, listSize: .medium, previewLines: counts.lines(of: group.id) ?? 0, nameLines: nameLines)
        let row = RoomListRowView(frame: NSRect(x: 0, y: 0, width: 360, height: height))
        row.configure(group, density: .standard, locale: locale, time: time, avatars: RecordingRoomAvatars())
        row.layoutSubtreeIfNeeded()

        #expect(nameLines == 2)
        #expect(height == 96.5)
        #expect(row.nameLines == ["Adam Simmons, Shambu", "Pujar"])
        #expect(abs(row.timeFrame.midY - row.partFrames.name.midY) <= 1)
        #expect(row.previewLineFrames.map(\.frame.midY) == [68.25])
    }

    @Test func aShortFollowUpNeverSkipsTheCorrectionBeforeIt() throws {
        let question = "Can we start at eleven?"
        let correction = "Actually, keep it at ten."
        let preview = RoomPreview.exchange(earlier: [UserText(question), UserText(correction)], latest: UserText("Thanks!"))
        let item = try Self.item("Noel", direct: true, preview: preview)
        let row = RoomListRowView(frame: NSRect(x: 0, y: 0, width: 465, height: StandardRowGeometry.height(previewLines: 2)))
        row.configure(item, density: .standard, locale: Locale(identifier: "en_US_POSIX"), time: "8:12 AM", avatars: RecordingRoomAvatars())
        row.layoutSubtreeIfNeeded()
        #expect(row.previewLineFrames.map(\.text) == [question, correction + "  ·  Thanks!"])
        row.frame.size.width = 254
        row.layoutSubtreeIfNeeded()
        #expect(row.previewLineFrames.map(\.text) == [correction, "Thanks!"])
    }

    @Test func standardRowDiscardsANameMeasurementFromItsOldWidth() async throws {
        let item = try Self.item("Adam Simmons, Shambu Pujar", direct: true, preview: .text(UserText("Thanks, see you then")))
        let row = RoomListRowView(frame: NSRect(x: 0, y: 0, width: 170, height: 74))
        var widths: [CGFloat] = []
        row.onNameLines = { _, width in widths.append(width) }
        row.configure(item, density: .standard, locale: Locale(identifier: "en_US_POSIX"), time: "January 28th", avatars: RecordingRoomAvatars())

        func deliverReports() async {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                DispatchQueue.main.async { continuation.resume() }
            }
        }

        row.layout()
        await deliverReports()
        #expect(widths == [170])

        widths.removeAll()
        row.layout()
        row.frame.size.width = 360
        await deliverReports()
        #expect(widths.isEmpty)
    }

    /// A standard row is as tall as its preview, as Slack's list with previews (sidebar/011 at 1.5 px/pt: a row with one
    /// line is 110 px): 68 pt with none, its name centred on the 36 pt avatar at (16, 16); 74 pt with one line; 96.5 pt with
    /// two, at most; the list asks the table for each row's height by its measured lines, so a room with no preview keeps
    /// no empty band. A list update measures only the previews that changed: the rest keep the lines measured before at
    /// the same width.
    @Test func standardRowsAreAsTallAsTheirPreview() throws {
        let locale = Locale(identifier: "en_US_POSIX")
        let bare = try Self.item("Roadmap")
        let one = try Self.item("Ava", direct: true, preview: .text(UserText("Hi")))
        let two = try Self.item("Bob", direct: true, preview: .text(UserText("Sounds good, talk soon, and bring the extra rope for the second pitch")))
        let width = StandardRowGeometry.previewWidth(rowWidth: 260, trailingInset: 16)
        var cache = RowHeightCache()

        let counts = PreviewLineCounts(measuring: [bare, one, two].map { SidebarRow.room($0, in: .rooms) }, density: .standard, width: width)
        let heights = [bare, one, two].map { cache.height(of: .room, density: .standard, listSize: .medium, previewLines: counts.lines(of: $0.id) ?? -1) }
        let compact = PreviewLineCounts(measuring: [SidebarRow.room(two, in: .rooms)], density: .compact, width: width)
        let changed = try Self.item("Ava", direct: true, preview: .text(UserText("Sounds good, talk soon, and bring the extra rope for the second pitch")))
        let update = PreviewLineCounts(measuring: [bare, changed, two].map { SidebarRow.room($0, in: .rooms) }, density: .standard, width: width, earlier: counts)
        let row = RoomListRowView(frame: NSRect(x: 0, y: 0, width: 260, height: heights[0]))
        row.configure(bare, density: .standard, locale: locale, time: "9:12 AM", avatars: RecordingRoomAvatars())
        row.layoutSubtreeIfNeeded()

        #expect(heights == [68, 74, 96.5])
        #expect(compact.lines(of: two.id) == nil)
        #expect(counts.typeset == 3 && update.typeset == 1 && update.lines(of: changed.id) == 2)
        #expect(row.partFrames.avatar == NSRect(x: 16, y: 16, width: 36, height: 36))
        #expect(abs(row.nameFrame.midY - 34) <= 1)
        #expect(abs(row.timeFrame.midY - 34) <= 1)
    }

    /// A width change typesets no preview (a live drag of the divider asks for one each frame): the lines at each new
    /// width come from the one-line widths measured once, and agree with the line break the row itself draws; only a
    /// changed text is typeset again, and compact rows keep what was measured for the standard rows.
    @Test func widthChangesTypesetNoPreview() throws {
        let font = FabricFont.font(size: StandardRowGeometry.previewSize, weight: .regular, design: .standard)
        let texts = ["Hi", "Sounds good, talk soon", "Sounds good, talk soon, and bring the extra rope for the second pitch", "", "On my way"]
        let items = try texts.enumerated().map { index, text in
            try Self.item("Room \(index)", preview: text.isEmpty ? .none : .text(UserText(text)))
        }
        let rows = items.map { SidebarRow.room($0, in: .rooms) }
        let widths: [CGFloat] = [244, 150, 330, 90, 500]

        var counts = PreviewLineCounts(measuring: rows, density: .standard, width: widths[0])
        let first = counts.typeset
        var typesetAfter: [Int] = []
        var agree: [Bool] = []
        for width in widths.dropFirst() {
            counts = PreviewLineCounts(measuring: rows, density: .standard, width: width, earlier: counts)
            typesetAfter.append(counts.typeset)
            agree.append(zip(items, texts).allSatisfy { item, text in counts.lines(of: item.id) == PreviewLines.count(text, font: font, width: width) })
        }
        let compact = PreviewLineCounts(measuring: rows, density: .compact, width: 200, earlier: counts)
        let back = PreviewLineCounts(measuring: rows, density: .standard, width: 244, earlier: compact)

        #expect(first == texts.count)
        #expect(typesetAfter == [0, 0, 0, 0], "\(typesetAfter)")
        #expect(agree.allSatisfy { $0 }, "\(agree)")
        #expect(compact.lines(of: items[2].id) == nil && back.typeset == 0 && back.lines(of: items[2].id) == 2)
    }

    /// The list redraws its rows' presence only when a presence state changed: the relay also wakes for typing, for
    /// receipts and for a new status message, which change no mark; a person's state reads from the one snapshot taken.
    @Test func presenceRedrawsOnlyWhenAStateTheRowsDrawChanged() throws {
        let ava = try UserId("@ava:example.org"), ben = try UserId("@ben:example.org")
        let now = ManualTimeSource().continuous.continuousInstant
        let report = { (state: String?, status: String?) in
            PresenceReport(state: state, currentlyActive: nil, lastActive: .notReported, statusMessage: status, displayName: nil, avatarURL: nil, received: now)
        }
        var maps = EphemeralMaps()
        maps.presence = [ava: report("online", nil)]
        var presence = ListPresence()

        let first = presence.take(maps)
        maps.typing = [try RoomId("!room:example.org"): [ben]]
        maps.revision += 1
        let typing = presence.take(maps)
        maps.presence[ava] = report("online", "lunch")
        let status = presence.take(maps)
        maps.presence[ava] = report("unavailable", "lunch")
        let away = presence.take(maps)
        maps.presence[ben] = report("online", nil)
        let arrived = presence.take(maps)

        #expect([first, typing, status, away, arrived] == [true, false, false, true, true])
        #expect(presence.state(of: ava) == .unavailable && presence.state(of: ben) == .online)
        #expect(presence.state(of: try UserId("@cleo:example.org")) == nil)
    }

    /// The list header's New Message glyph is Slack's compose glyph, 17 x 17 pt (a 16x render of the reference Slack's
    /// button, 2026-12-05), and Filter is Slack's gear, 18 pt across; both stay in Slack's 28 x 28 pt buttons.
    @Test func newMessageGlyphIsSlacksComposeSize() throws {
        let header = ListHeaderView(frame: NSRect(x: 0, y: 0, width: 260, height: 50))
        header.show(ListHeaderContent(title: "example.org", topic: nil, filter: nil))
        header.layoutSubtreeIfNeeded()

        let compose = try #require(header.symbolInk(of: header.newMessage))
        let filter = try #require(header.symbolInk(of: header.filter))

        #expect(abs(compose.width - 17) <= 0.5 && abs(compose.height - 17) <= 0.5, "\(compose)")
        #expect(abs(filter.width - 18) <= 0.75 && abs(filter.height - 18) <= 0.75, "\(filter)")
        #expect(header.newMessage.frame.size == NSSize(width: 28, height: 28))
    }

    /// A standard row's time reads as Slack's list writes it (sidebar/009): the time today, "Yesterday", the weekday
    /// within six days, then the month and day, with the year only before this year; never a numeric date. Now is
    /// Tuesday, May 5, 2026, 13:00 UTC.
    @Test func standardRowTimesReadAsSlacksList() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "UTC"))
        let style = RelativeTimeStyle(formatter: TimeFormatter(calendar: calendar, locale: Locale(identifier: "en_US_POSIX")))
        let now = Date(timeIntervalSince1970: 1_777_986_000)
        let hour: Int64 = 3_600_000
        let base = Int64(now.timeIntervalSince1970) * 1_000
        let ages: [Int64] = [2 * hour, 24 * hour, 4 * 24 * hour, 11 * 24 * hour, 400 * 24 * hour, 0]

        let times = try ages.map { age in
            RoomListText.time(of: try Self.item("Room", activity: age == 0 ? 0 : base - age), style: style, now: now)
        }

        #expect(times[0].hasPrefix("11:00") && times[0].hasSuffix("AM"))
        #expect(Array(times.dropFirst()) == ["Yesterday", "Friday", "Apr 24", "Mar 31, 2025", ""])
    }

    /// An invitation's standard row previews who sent it with their user ID, "Sam Taylor (@sam:example.org) invited you"
    /// over the preview's two lines (C34, hostile-input A6), and has no suffix; its compact row, which has no preview line, ends its name with the ID;
    /// VoiceOver reads the ID at both densities.
    @Test func invitationRowPreviewsItsInviterWithTheirID() throws {
        let sam = try UserId("@sam:example.org")
        let invite = try Self.item("Book Club", section: .invites, preview: .invitation(from: InviterName(user: sam, name: UserText("Sam Taylor"))))
        let standard = RoomListRowView(frame: NSRect(x: 0, y: 0, width: 300, height: 64))
        let compact = RoomListRowView(frame: NSRect(x: 0, y: 0, width: 300, height: RoomListRowView.invitationHeight(.medium)))

        standard.configure(invite, density: .standard, locale: Locale(identifier: "en_US_POSIX"), time: "", avatars: RecordingRoomAvatars())
        standard.layoutSubtreeIfNeeded()
        compact.configure(invite, density: .compact, locale: Locale(identifier: "en_US_POSIX"), time: "", avatars: RecordingRoomAvatars())
        compact.layoutSubtreeIfNeeded()

        let isolates = { (text: String) in String(String.UnicodeScalarView(text.unicodeScalars.filter { !(0x2066...0x2069).contains($0.value) })) }
        #expect(standard.previewLineFrames.map { isolates($0.text) }.joined(separator: " ") == "Sam Taylor (@sam:example.org) invited you")
        #expect(standard.suffixText.isEmpty)
        #expect(compact.suffixText == "@sam:example.org")
        #expect(standard.spokenLabel.map(isolates)?.contains("@sam:example.org") == true)
        #expect(compact.spokenLabel.map(isolates)?.contains("@sam:example.org") == true)
    }

    @Test func shortAliasSuffixesKeepTheirSharedRoomName() throws {
        let title = "Production proofs"
        var rooms = try ["fr", "ar"].map { language in
            RoomListItem(
                id: try RoomId("!\(language):example.org"), section: .rooms, title: .plain(UserText(title)), avatar: .none,
                preview: .none, badge: language == "fr" ? .quiet : .none, directness: .notDirect, encryption: .unknown,
                sendQueue: .empty, health: .healthy, addresses: [try RoomAlias("#publications-autumn-print-\(language):example.org")])
        }
        RoomListItem.distinguishNames(in: &rooms, own: try UserId("@reader:example.org"))
        let row = RoomListRowView(frame: NSRect(x: 0, y: 0, width: 268, height: 28))
        for room in rooms {
            let address = try #require(room.addressLabel)
            row.configure(room, density: .compact, locale: .current, avatars: RecordingRoomAvatars())
            for width in [268, 520, 268] {
                row.frame.size.width = CGFloat(width)
                row.layoutSubtreeIfNeeded()
                #expect(row.nameLines == [title])
                #expect(row.suffixText == (width == 520 ? address.text : address.compact))
                #expect(row.spokenLabel?.contains(address.full) == true)
            }
        }
    }

    @Test func identicalInvitationsKeepTheDistinguishingPartOfTheInviter() throws {
        let area = "Brand guidelines and visual presentations · Spring programme"
        let senders = ["print", "digital"]
        for sameSender in [false, true] {
            var invites = try senders.map { office in
                let user = try UserId("@operations.publications.regional.office.\(sameSender ? "print" : office):example.org")
                let inviter = InviterName(user: user, name: UserText("Office"))
                return RoomListItem(
                    id: try RoomId("!\(office)-edition:example.org"), section: .invites, title: .plain(UserText(area)), avatar: .none,
                    preview: .invitation(from: inviter), badge: .none, directness: .notDirect, encryption: .unknown, sendQueue: .empty, health: .healthy)
            }
            RoomListItem.distinguishNames(in: &invites, own: try UserId("@reader:example.org"))
            let row = RoomListRowView(frame: NSRect(x: 0, y: 0, width: 181, height: RoomListRowView.invitationHeight(.medium)))
            for width in [181, 260, 451, 181] {
                row.frame.size.width = CGFloat(width)
                var visible: [String] = []
                for (office, invite) in zip(senders, invites) {
                    row.configure(invite, density: .compact, locale: .current, avatars: RecordingRoomAvatars())
                    row.layoutSubtreeIfNeeded()
                    let text = row.nameLines.joined() + row.suffixText
                    visible.append(text)
                    if !sameSender { #expect(text.contains(office)) }
                    #expect(row.spokenLabel?.contains(invite.id.rawValue) == true)
                    #expect(row.spokenLabel?.contains("@operations.publications.regional.office.") == true)
                }
                #expect(visible[0] != visible[1])
            }
        }
    }

    /// Keep both ends of different invitation titles when the inviter is the same.
    @Test func twoInvitationsFromOneInviterDrawDifferentRowsInTheNarrowestList() throws {
        let inviter = InviterName(user: try UserId("@alexandra.konstantinopoulou:community.example.org"), name: UserText("Alexandra"))
        let names = ["Invitation to the table", "Invitation to the quarterly planning review"]
        let items = try names.map { try Self.item($0, section: .invites, preview: .invitation(from: inviter)) }

        let drawn = try items.map { item in
            let row = RoomListRowView(frame: NSRect(x: 0, y: 0, width: 200, height: RoomListRowView.invitationHeight(.medium)))
            row.appearance = NSAppearance(named: .aqua)
            row.configure(item, density: .compact, locale: Locale(identifier: "en_US_POSIX"), avatars: RecordingRoomAvatars())
            row.layoutSubtreeIfNeeded()
            let rep = try #require(row.bitmapImageRepForCachingDisplay(in: row.bounds))
            row.cacheDisplay(in: row.bounds, to: rep)
            return rep.tiffRepresentation
        }

        #expect(drawn[0] != nil && drawn[0] != drawn[1], "both invitation rows draw the same pixels")
    }

    /// The compact row's leading slot follows the conversation's kind (C34): a room its join rule's glyph; a one-to-one
    /// direct conversation the person's avatar; an unnamed direct conversation with two or more others Slack's group
    /// mark (shell/020): its first other member's 14 pt default avatar at the slot's top leading corner and a 13 pt chip
    /// with their number over the bottom trailing corner, and no glyph or row avatar; the server notices room its
    /// monogram with the seal badge; a space invitation the space's avatar.
    @Test func compactLeadingSlotFollowsTheConversationsKind() throws {
        let group = RoomListItem(
            id: try RoomId("!group:example.org"), section: .rooms, title: .plain(UserText("Ava Chen, Ben Ortiz, and Maya Lindqvist")), avatar: .none,
            preview: .none, badge: .none, directness: .direct, encryption: .unknown, sendQueue: .empty, health: .healthy, otherMembers: 3,
            groupLead: try UserId("@ava:example.org"))
        let space = RoomListItem(
            id: try RoomId("!guild:example.org"), section: .invites, title: .plain(UserText("Guild")), avatar: .none, preview: .none, badge: .none,
            directness: .notDirect, encryption: .unknown, sendQueue: .empty, health: .healthy, kind: .space)
        let items = [
            try Self.item("Design", access: .open), try Self.item("Ava", direct: true), group, try Self.item("Notices", section: .serverNotices), space,
        ]

        let rows = items.map { item in
            let row = RoomListRowView(frame: NSRect(x: 0, y: 0, width: 260, height: 28))
            row.configure(item, density: .compact, locale: Locale(identifier: "en_US_POSIX"), avatars: RecordingRoomAvatars())
            row.layoutSubtreeIfNeeded()
            return row
        }

        #expect(rows.map(\.leadingSlot) == [.glyph(.open), .person, .countTile(3), .serverNotices, .space])
        #expect(rows.map(\.shownCountTile) == [nil, nil, 3, nil, nil])
        #expect(rows.map { $0.partFrames.glyph != nil } == [true, false, false, false, false])
        #expect(rows.map { $0.partFrames.avatar != nil } == [false, true, false, true, true])
        #expect(rows.map(\.avatarMark) == [.none, .none, .none, .badge(.seal), .none])
        #expect(rows[2].groupGlyph?.avatar.content == .person("@ava:example.org"))
        #expect(rows[2].groupGlyph?.avatar.frame == CGRect(x: 0, y: 0, width: 11, height: 11))
        #expect(rows[2].groupGlyph?.chipFrame == CGRect(x: 6, y: 6, width: 10, height: 10))
    }

    /// The group glyph's chip takes Slack's colours in each mode: in light a white chip under dark digits (shell/020);
    /// in dark a chip of the pane's own colour under white digits (sidebar/036, 056), never the light chip.
    @Test func groupGlyphChipTakesSlacksColoursInEachMode() {
        let modes: [NSAppearance.Name] = [.aqua, .darkAqua]

        let drawn = modes.map { name in
            let glyph = GroupGlyphView(count: 2, side: 20)
            glyph.appearance = NSAppearance(named: name)
            glyph.layoutSubtreeIfNeeded()
            return (glyph.chipColour, glyph.digitsColour)
        }

        let light = drawn[0], dark = drawn[1]
        #expect(light.0 == FabricColor.resolved(.listTextUnread, in: .light).color.cgColor)
        #expect(light.1 == FabricColor.resolved(.listCountText, in: .light).color)
        #expect(dark.0 == FabricColor.resolved(.listWashOpaque, in: .dark).color.cgColor)
        #expect(dark.1 == FabricColor.resolved(.listTextUnread, in: .dark).color)
        #expect(FabricColor.resolved(.listWashOpaque, in: .dark).relativeLuminance < 0.05)
        #expect(FabricColor.resolved(.listTextUnread, in: .dark).relativeLuminance > 0.8)
        #expect(FabricColor.resolved(.listTextUnread, in: .light).relativeLuminance > 0.8)
        #expect(FabricColor.resolved(.listCountText, in: .light).relativeLuminance < 0.1)
    }

    @Test(arguments: [RoomListDensity.compact, .standard])
    func aLongChannelKeepsItsBeginningAndUsesOnlyTheTitleForHelp(_ density: RoomListDensity) throws {
        let title = "Contracts Team Retreat in June with the Platform, Research and Support teams"
        let item = try Self.item(title, preview: .text(UserText("A different sentence from the last message")))
        let row = RoomListRowView(frame: CGRect(x: 0, y: 0, width: 200, height: density.rowHeight()))

        row.configure(item, density: density, locale: Locale(identifier: "en_US_POSIX"), avatars: RecordingRoomAvatars())
        row.layoutSubtreeIfNeeded()
        let name = try #require(row.subviews.compactMap { $0 as? RowLabel }.first { $0.stringValue.hasPrefix("Contracts") })

        #expect(name.stringValue == title)
        #expect(name.lineBreakMode == .byTruncatingTail)
        #expect(row.toolTip == title)
    }

    /// A conversation with one person names them alone and keeps their user ID for the help tag, in both densities
    /// (`PersonName`, lead 2026-11-23); a group's row carries no help tag while its name fits; a person from another
    /// server named like someone the account knows has their server dimmed after the name.
    @Test func aPersonsRowKeepsTheirUserIDInTheHelpTag() throws {
        let one = RoomListItem(
            id: try RoomId("!ava:example.org"), section: .rooms, title: .plain(UserText("Ava")), avatar: .none, preview: .none, badge: .none,
            directness: .direct, encryption: .unknown, sendQueue: .empty, health: .healthy, directPeer: try UserId("@ava:example.org"))
        let group = RoomListItem(
            id: try RoomId("!group:example.org"), section: .rooms, title: .plain(UserText("Ben, Cleo and Dan")), avatar: .none, preview: .none,
            badge: .none, directness: .direct, encryption: .unknown, sendQueue: .empty, health: .healthy, otherMembers: 3,
            groupLead: try UserId("@ben:example.org"))

        let tags = [(one, RoomListDensity.compact), (one, .standard), (group, .compact), (group, .standard)].map { item, density in
            let row = RoomListRowView(frame: NSRect(x: 0, y: 0, width: 260, height: density.rowHeight()))
            row.configure(item, density: density, locale: Locale(identifier: "en_US_POSIX"), avatars: RecordingRoomAvatars())
            row.layoutSubtreeIfNeeded()
            return row.toolTip
        }

        let outside = RoomListItem(
            id: try RoomId("!bea:example.org"), section: .rooms, title: .plain(UserText("Ava")), avatar: .none, preview: .none, badge: .none,
            directness: .direct, encryption: .unknown, sendQueue: .empty, health: .healthy, directPeer: try UserId("@ava:evil.example"),
            peerAside: try ServerName("evil.example"))
        let row = RoomListRowView(frame: NSRect(x: 0, y: 0, width: 260, height: RoomListDensity.standard.rowHeight()))
        row.configure(outside, density: .standard, locale: Locale(identifier: "en_US_POSIX"), avatars: RecordingRoomAvatars())
        row.layoutSubtreeIfNeeded()

        #expect(tags == ["@ava:example.org", "@ava:example.org", nil, nil])
        #expect(row.suffixText == "evil.example")
    }

    /// A direct conversation shows its person's photo, as their messages do: a one-to-one row asks for the person's
    /// photo (not the room's) and shows it once decoded; a group's row, compact or standard, shows its group glyph with
    /// the first member's photo in it, never one person's avatar for the whole group (sidebar/036).
    @Test func directRowsShowTheirPeoplesPhotos() throws {
        let person = try MxcUri("mxc://example.org/ava")
        let lead = try MxcUri("mxc://example.org/ben")
        let one = RoomListItem(
            id: try RoomId("!ava:example.org"), section: .rooms, title: .plain(UserText("Ava")), avatar: .media(try MxcUri("mxc://example.org/room")),
            preview: .none, badge: .none, directness: .direct, encryption: .unknown, sendQueue: .empty, health: .healthy,
            directPeer: try UserId("@ava:example.org"), personAvatar: person)
        let group = RoomListItem(
            id: try RoomId("!group:example.org"), section: .rooms, title: .plain(UserText("Ben, Cleo and Dan")), avatar: .none, preview: .none,
            badge: .none, directness: .direct, encryption: .unknown, sendQueue: .empty, health: .healthy, otherMembers: 3,
            groupLead: try UserId("@ben:example.org"), personAvatar: lead)
        let avatars = RecordingRoomAvatars()

        let rows = [(one, RoomListDensity.compact), (group, .compact), (group, .standard)].map { item, density in
            let row = RoomListRowView(frame: NSRect(x: 0, y: 0, width: 260, height: density.rowHeight()))
            row.configure(item, density: density, locale: Locale(identifier: "en_US_POSIX"), avatars: avatars)
            row.layoutSubtreeIfNeeded()
            return row
        }
        avatars.deliverToAll(try RoomListAvatarTests.image())

        #expect(avatars.asked == [person, lead, lead])
        #expect(rows[0].showsAvatarImage)
        #expect(rows[2].leadingSlot == .countTile(3) && rows[2].partFrames.avatar == nil)
        #expect(rows[2].groupGlyph?.frame == NSRect(x: 16, y: 16, width: 36, height: 36))
        for row in rows.dropFirst() {
            guard case .photo = row.groupGlyph?.avatar.content else {
                Issue.record("the group glyph shows \(String(describing: row.groupGlyph?.avatar.content))")
                continue
            }
        }
    }

    /// On the selected pill the group glyph follows the row (C34): in both modes its chip takes the pill's own colour
    /// under digits of the selected text's colour, a notch in the avatar as Slack's chip is on a light surface
    /// (shell/020) and a dark one (sidebar/036), never the plain row's white chip or a near-black square; the 14 pt
    /// avatar takes the pill as its surface; back on the pane it takes Slack's pane colours again.
    @Test func groupGlyphFollowsTheSelectedPill() throws {
        let group = RoomListItem(
            id: try RoomId("!group:example.org"), section: .rooms, title: .plain(UserText("Ava, Ben and Cleo")), avatar: .none, preview: .none, badge: .none,
            directness: .direct, encryption: .unknown, sendQueue: .empty, health: .healthy, otherMembers: 2, groupLead: try UserId("@ava:example.org"))
        let modes: [(NSAppearance.Name, DesignAppearance)] = [(.aqua, .light), (.darkAqua, .dark)]

        let drawn = modes.map { name, _ in
            let row = RoomListRowView(frame: NSRect(x: 0, y: 0, width: 260, height: 28))
            row.appearance = NSAppearance(named: name)
            row.configure(group, density: .compact, locale: Locale(identifier: "en_US_POSIX"), avatars: RecordingRoomAvatars())
            row.isSelected = true
            row.layoutSubtreeIfNeeded()
            let selected = (row.groupGlyph?.chipColour, row.groupGlyph?.digitsColour, row.groupGlyph?.avatar.surface)
            row.isSelected = false
            row.layoutSubtreeIfNeeded()
            return (selected, (row.groupGlyph?.chipColour, row.groupGlyph?.avatar.surface))
        }

        let light = drawn[0], dark = drawn[1]
        #expect(light.0.0 == FabricColor.resolved(.listSelected, in: .light).color.cgColor)
        #expect(light.0.1 == FabricColor.resolved(.listSelectedText, in: .light).color)
        #expect(dark.0.0 == FabricColor.resolved(.listSelected, in: .dark).color.cgColor)
        #expect(dark.0.1 == FabricColor.resolved(.listSelectedText, in: .dark).color)
        #expect(light.0.2 == .listSelected && dark.0.2 == .listSelected)
        #expect(light.1.0 == FabricColor.resolved(.listTextUnread, in: .light).color.cgColor && light.1.1 == .listPane)
        #expect(dark.1.0 == FabricColor.resolved(.listWashOpaque, in: .dark).color.cgColor && dark.1.1 == .listPane)
    }

    /// A group direct conversation with its own `m.room.avatar` shows that photo (C28 rule 3), at the row's avatar size
    /// in place of the group mark, its monogram until the photo arrives; a group without one keeps the mark with its
    /// first member's photo.
    @Test func groupWithItsOwnPhotoShowsIt() throws {
        let roomPhoto = try MxcUri("mxc://example.org/team-photo")
        let lead = try MxcUri("mxc://example.org/ben")
        let make = { (avatar: RoomAvatar) in
            RoomListItem(
                id: try RoomId("!group:example.org"), section: .rooms, title: .plain(UserText("Ben, Cleo and Dan")), avatar: avatar, preview: .none,
                badge: .none, directness: .direct, encryption: .unknown, sendQueue: .empty, health: .healthy, otherMembers: 3,
                groupLead: try UserId("@ben:example.org"), personAvatar: lead)
        }
        let withPhoto = try make(.media(roomPhoto)), without = try make(.none)
        let avatars = RecordingRoomAvatars()

        let rows = [withPhoto, without].map { item in
            let row = RoomListRowView(frame: NSRect(x: 0, y: 0, width: 260, height: 28))
            row.configure(item, density: .compact, locale: Locale(identifier: "en_US_POSIX"), avatars: avatars)
            row.layoutSubtreeIfNeeded()
            return row
        }
        let beforeDelivery = rows[0].avatarContent
        avatars.deliverToAll(try RoomListAvatarTests.image())

        #expect(avatars.asked == [roomPhoto, lead])
        #expect(rows[0].leadingSlot == .groupPhoto && rows[0].groupGlyph == nil && rows[0].showsAvatarImage)
        #expect(rows[0].partFrames.avatar?.size == NSSize(width: 16, height: 16))
        #expect(beforeDelivery == .roomMonogram(roomID: "!group:example.org", name: "Ben, Cleo and Dan"))
        #expect(rows[1].leadingSlot == .countTile(3) && rows[1].groupGlyph != nil && !rows[1].showsAvatarImage)
    }

    /// A space scope lists its own children in Rooms and each direct subspace in a section after it, in the space's
    /// order, holding the subspace's rooms and those of its descendants; a room two subspaces list shows in both; a
    /// tagged room stays in its tag's section only; the account's scope has no subspace section.
    @Test func subspacesBecomeSectionsAndDeeperLevelsFlatten() throws {
        let own = try Self.item("Own"), interviews = try Self.item("Interviews"), prototypes = try Self.item("Prototypes")
        let shared = try Self.item("Shared"), tagged = try Self.item("Tagged", tags: [Self.tag("work")])
        let research = try RoomId("!research:example.org"), studio = try RoomId("!studio:example.org")
        let sections = SpaceSections(
            children: [own.id, research, studio],
            subspaces: [
                SubspaceSection(space: research, name: .plain(UserText("Research")), rooms: [interviews.id, prototypes.id, shared.id, tagged.id]),
                SubspaceSection(space: studio, name: .plain(UserText("Studio")), rooms: [shared.id]),
            ])
        let items = [own, interviews, prototypes, shared, tagged]

        let scoped = SidebarLayout.rows(
            of: items, collapsed: [], selected: nil, filter: SidebarFilter(), space: SidebarSpace(sections, locale: Locale(identifier: "en_US_POSIX")))
        let account = SidebarLayout.rows(of: items, collapsed: [], selected: nil, filter: SidebarFilter())

        #expect(
            Self.outline(scoped) == [
                "[work]", "Tagged", "[Rooms]", "Own", "[Research]", "Interviews", "Prototypes", "Shared", "[Studio]", "Shared",
            ])
        #expect(Self.outline(account) == ["[work]", "Tagged", "[Rooms]", "Interviews", "Own", "Prototypes", "Shared"])
    }

    /// The header names the scope as Slack names its workspace (C32; owner-01, owner-02, sidebar/046): the whole account
    /// by its server at 50 pt with the chevron, the name and chevron opening the account menu; a space with a topic by
    /// its name, Slack's thin `chevron.down` 7.5 pt after its text (5.5 after the label) that opens the space menu and the
    /// topic's first line, at 66 pt; a space without one at 50 pt, chevron included; the DMs view "Direct messages" at
    /// 50 pt with no chevron and no Filter, its Unread switch (Slack's 28 x 18 pt) 10 pt before New Message with its
    /// label 8 pt before it in Slack's 12 pt Bold (sidebar/011). At 200 pt the title uses the rail's short label,
    /// which leaves enough space for both controls, and the full name remains available to VoiceOver.
    @Test func listHeaderShowsScopeNameAndTopic() {
        let header = ListHeaderView(frame: NSRect(x: 0, y: 0, width: 260, height: 66))
        let pane = NSView(frame: header.frame)
        pane.addSubview(header)
        var opened = 0
        header.scopeButton.scopeMenu = {
            opened += 1
            return nil
        }
        let read = { () -> (title: String, topic: String?, height: CGFloat, chevron: Bool) in
            header.layoutSubtreeIfNeeded()
            return (header.title, header.topicText, header.height, header.chevronShown)
        }

        header.show(ListHeaderContent(title: "example.org", topic: nil, filter: nil))
        let home = read()
        let homeSwitch = header.unreadSwitchShown
        let homePressed = header.scopeButton.accessibilityPerformPress()
        header.show(ListHeaderContent(title: "Climbing Club", topic: "Weekend trips", filter: nil, kind: .space))
        let space = read()
        let chevronGap = header.chevronFrame.minX - header.titleFrame.maxX
        let pressed = header.scopeButton.accessibilityPerformPress()
        let hit = header.hitTest(pane.convert(NSPoint(x: header.titleFrame.midX, y: header.titleFrame.midY), from: header)) === header.scopeButton
        header.show(ListHeaderContent(title: "Book Club", topic: nil, filter: nil, kind: .space))
        let bare = read()
        header.frame.size.width = 200
        header.show(ListHeaderContent(title: "Direct messages", topic: nil, filter: nil, kind: .directMessages))
        let dms = read()
        let spoken = header.spokenTitle
        let switchFrame = header.unreadSwitch.frame
        let newMessage = header.newMessage.frame
        let narrow = (header.titleTruncated, header.switchLabelShown)
        let narrowTitle = header.titleFrame
        let labelFont = header.switchLabelFont
        header.frame.size.width = 340
        let expanded = read()
        let wide = (header.titleTruncated, header.switchLabelShown)

        #expect(home.title == "example.org" && home.topic == nil && home.height == 50 && home.chevron && !homeSwitch)
        #expect(space.title == "Climbing Club" && space.topic == "Weekend trips" && space.height == 66 && space.chevron)
        #expect(chevronGap == 5.5)
        #expect(!homePressed && !pressed && opened == 2 && hit)
        #expect(bare.title == "Book Club" && bare.topic == nil && bare.height == 50 && bare.chevron)
        #expect(dms.title == "DMs" && dms.height == 50 && !dms.chevron && header.unreadSwitchShown && header.filter.isHidden)
        #expect(spoken == "Direct messages" && expanded.title == "Direct messages")
        #expect(switchFrame.size == ListSwitch.size && newMessage.minX - switchFrame.maxX == 10 && abs(switchFrame.midY - newMessage.midY) <= 1)
        #expect(narrow == (false, true) && wide == (false, true))
        #expect(narrowTitle.maxX <= switchFrame.minX - 7)
        #expect(labelFont?.fontName == "Lato-Bold" && labelFont?.pointSize == 12, "\(String(describing: labelFont))")

        header.frame.size.width = 179
        header.show(ListHeaderContent(title: "localhost", topic: nil, filter: nil))
        _ = read()
        let nameFits = !header.titleTruncated
        header.show(ListHeaderContent(title: "A workspace with an especially long name", topic: nil, filter: nil))
        _ = read()
        let separateTargets = header.scopeButton.frame.maxX <= header.filter.frame.minX
        #expect(nameFits && separateTargets)
    }

    /// The gear always offers Manage my sidebar. An active filter adds emphasis and a spoken subtitle.
    @Test func filterButtonIsSlacksGearEmphasisedWhileAFilterIsOn() {
        let header = ListHeaderView(frame: NSRect(x: 0, y: 0, width: 260, height: 50))

        header.show(ListHeaderContent(title: "Home", topic: nil, filter: nil))
        let off = (header.filter.image?.size, header.filterOn, header.filter.accessibilityLabel())
        header.show(ListHeaderContent(title: "Home", topic: nil, filter: L10n.listFilterUnreads()))
        let on = (header.filter.image?.size, header.filterOn, header.filter.accessibilityLabel())

        #expect(off.0 == CGSize(width: 18, height: 18) && !off.1 && off.2 == L10n.tooltipManageSidebar())
        #expect(on.0 == CGSize(width: 18, height: 18) && on.1 && on.2 == L10n.tooltipManageSidebar() + ", " + L10n.listFilterOn(filter: L10n.listFilterUnreads()))
    }

    /// The DMs view lists every direct conversation and nothing else, with no section headers: invitations to direct
    /// conversations and the server notices room included (here all at one time, so ordered by room ID); with Unread on, only the unread ones and the selected one.
    @Test func dmsViewListsEveryDirectConversation() throws {
        let ava = try Self.item("Ava", direct: true)
        let items = [
            try Self.item("Room", badge: .notify(.exact(1))), ava, try Self.item("Bob", badge: .notify(.exact(2)), direct: true),
            try Self.item("Invite", section: .invites, direct: true), try Self.item("Notices", section: .serverNotices, badge: .notify(.exact(1))),
            try Self.item("Cleo", direct: true, tags: [Self.tag("work")]),
        ]

        let all = SidebarLayout.directMessageRows(of: items, selected: nil, filter: SidebarFilter())
        let unread = SidebarLayout.directMessageRows(of: items, selected: ava.id, filter: SidebarFilter(unread: true))

        #expect(Self.outline(all) == ["Ava", "Bob", "Cleo", "Invite", "Notices"])
        #expect(Self.outline(unread) == ["Ava", "Bob", "Invite", "Notices"])
    }

    /// The DMs view lists its conversations by their latest activity, the most recent first, as Slack's DMs list does
    /// (sidebar/009), whatever their room list section: a favourite group from Oct 26 comes after a plain conversation
    /// from Oct 28 and one from Oct 27, and a Low Priority one from Oct 29 leads them; equal times sort by room ID.
    @Test func dmsViewListsTheMostRecentFirst() throws {
        let day: Int64 = 86_400_000
        let items = [
            try Self.item("Group", section: .favourites, direct: true, activity: 26 * day), try Self.item("Alice", direct: true, activity: 28 * day),
            try Self.item("Bob", direct: true, activity: 27 * day), try Self.item("Quiet", section: .lowPriority, direct: true, activity: 29 * day),
            try Self.item("Cleo", direct: true, activity: 27 * day),
        ]

        let rows = SidebarLayout.directMessageRows(of: Array(items.reversed()), selected: nil, filter: SidebarFilter())

        #expect(Self.outline(rows) == ["Quiet", "Alice", "Bob", "Cleo", "Group"])
    }

    /// The DMs view's Unread switch and Filter and sort's Unreads and All are one state: the switch turns the list's
    /// filter on and Unreads then reads chosen; choosing All turns it off and the switch follows. The switch is Slack's,
    /// not the system's: its 12 pt knob 3 pt in from the leading end while off and from the trailing end while on.
    @Test func unreadSwitchIsTheUnreadFilter() {
        let list = RoomListViewController(
            environment: RoomListEnvironment(
                scheduler: FrameScheduler(source: HandFrameSource()), clock: TimeSourceInstantClock(ManualTimeSource().timeSource), poster: RecordingPoster(),
                locale: Locale(identifier: "en_US_POSIX"), density: .compact, avatars: RecordingRoomAvatars(), open: { _, _ in }))
        _ = list.view

        list.header.show(ListHeaderContent(title: "Direct messages", topic: nil, filter: nil, kind: .directMessages))
        let shown = list.header.unreadSwitchShown
        let offKnob = list.header.unreadSwitch.knobFrame
        list.header.unreadSwitch.performClick(nil)
        let choices = list.filterChoices(tags: [])
        let afterSwitch = (list.filter.unread, choices.items.map(\.state))
        let onKnob = list.header.unreadSwitch.knobFrame
        choices.performActionForItem(at: 2)
        let afterAll = (list.filter.unread, list.header.unreadSwitch.state)

        #expect(shown)
        #expect(afterSwitch.0 && afterSwitch.1 == [.off, .on, .off])
        #expect(!afterAll.0 && afterAll.1 == .off)
        #expect(offKnob == NSRect(x: 3, y: 3, width: 12, height: 12) && onKnob == NSRect(x: 13, y: 3, width: 12, height: 12))
    }

    /// The gear's card holds one row, Filter and sort, naming the filter in force (and reading it after a comma) and
    /// opening its choices: "Filter conversations by:" over Unreads and All, the one in force chosen, then, only when
    /// there are user tags, a separator and "Filter by tag:" over the tags, the chosen one chosen, on Slack's 300 pt card.
    /// The gear's label names the filter in the card's words.
    @Test func gearCardHoldsFilterAndSortAndItsChoices() {
        let list = RoomListViewController(
            environment: RoomListEnvironment(
                scheduler: FrameScheduler(source: HandFrameSource()), clock: TimeSourceInstantClock(ManualTimeSource().timeSource), poster: RecordingPoster(),
                locale: Locale(identifier: "en_US_POSIX"), density: .compact, avatars: RecordingRoomAvatars(), open: { _, _ in }))

        let without = list.filterMenu(tags: [])
        list.setFilter(SidebarFilter(unread: true, tag: "work"))
        let with = list.filterMenu(tags: ["Climbing", "work"])
        let choices = with.items.first?.submenu

        #expect(without.items.map(\.title) == ["Filter and sort\tAll"])
        #expect(without.items.first?.accessibilityLabel() == "Filter and sort, All")
        #expect(without.items.first?.submenu?.items.map(\.title) == ["Filter conversations by:", "Unreads", "All"])
        #expect(without.items.first?.submenu?.items.map(\.state) == [.off, .off, .on])
        #expect(with.items.map(\.title) == ["Filter and sort\t" + ListFormatter.localizedString(byJoining: ["Unreads", "work"])])
        #expect(list.header.filter.slackTooltip?.subtitle == L10n.listFilterOn(filter: ListFormatter.localizedString(byJoining: ["Unreads", "work"])))
        #expect(choices?.items.map(\.title) == ["Filter conversations by:", "Unreads", "All", "", "Filter by tag:", "Climbing", "work"])
        #expect(choices?.items.map(\.state) == [.off, .on, .off, .off, .off, .off, .on])
        #expect(choices?.items.map(\.identifier) == [MenuCard.heading, MenuCard.option, MenuCard.option, nil, MenuCard.heading, MenuCard.option, MenuCard.option])
        #expect(choices?.minimumWidth == 300)
    }

    /// The height of a row is a lookup: a thousand lookups over every kind compute each kind's height once.
    @Test func heightOfRowIsACacheLookup() {
        var cache = RowHeightCache()
        let kinds: [RowHeightKind] = [.room, .firstHeader, .header]

        var heights: [CGFloat] = []
        for index in 0..<1_000 {
            heights.append(cache.height(of: kinds[index % 3], density: .compact, listSize: .medium))
        }

        #expect(cache.computed == 3)
        #expect(Array(heights.prefix(3)) == [28, 28, 38])
    }

    /// A row's label speaks its counts and states: a mention count, "alerts hidden", "not delivered" and a held row's
    /// suffix.
    @Test func rowLabelsCarryCountsAndState() throws {
        let locale = Locale(identifier: "en_US_POSIX")
        let muted = try Self.item("Design", badge: .highlight(.exact(2)), alerts: .hidden, send: .failed)
        let held = try Self.item("Climbing", standing: .held(.removed))

        let mutedLabel = RoomListText.accessibilityLabel(of: muted, locale: locale)
        let heldLabel = RoomListText.accessibilityLabel(of: held, locale: locale)

        #expect(mutedLabel == "Design, \(L10n.a11yMentionCount(count: 2)), alerts hidden, not delivered")
        #expect(heldLabel == "Climbing, removed")
    }

    /// VoiceOver reads one mention in the singular and a lower bound with its plus sign, never "1 mentions".
    @Test func rowLabelsReadOneMentionInTheSingular() throws {
        let locale = Locale(identifier: "en_US_POSIX")
        let one = try Self.item("Design", badge: .highlight(.exact(1)))
        let many = try Self.item("Design", badge: .highlight(.exact(3)))
        let atLeast = try Self.item("Design", badge: .highlight(.atLeast(99)))

        let labels = [one, many, atLeast].map { RoomListText.accessibilityLabel(of: $0, locale: locale) }

        #expect(labels == ["Design, 1 mention", "Design, 3 mentions", "Design, 99+ mentions"])
    }
}
