import AppKit
import FabricComponents
import FabricCore
import FabricPresentation
import FabricStore
import FabricStrings
import FabricSync
import FabricTestScratchTesting
import FabricTestViews
import Testing

@testable import FabricUI

/// The top of the Home list, Slack's sidebar over its Starred (the reference Slack, 2026-12-05): the links to the
/// account's pages, the rule under them, and Favourites always listed under the rule, with Slack's hint while it is empty.
/// The links take the rows' hover and the selected pill while their page shows; the arrows stop on them and pass the
/// rule and the hint; a press or Return opens a link's page; finding hides all of it; a room dropped on the hint becomes
/// a favourite.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct SidebarLinksTests {
    /// Every link, in Slack's order.
    static let links: [SidebarLink] = [.threads, .draftsAndSent, .directories]

    /// Alpha and Beta in Rooms and Zed in Low Priority, which starts collapsed; the list shows every link.
    static func scene() async throws -> (RoomListWindow, ListsStore) {
        let (window, store) = try await SidebarAddRowTests.scene()
        window.list.links = Self.links
        window.list.view.layoutSubtreeIfNeeded()
        return (window, store)
    }

    @Test func shrinkingPastTheStarredHintDoesNotCutThroughThreads() async throws {
        let store = try await ListsStore.make()
        let rooms = (0..<12).map { SidebarListControllerTests.id("studio\($0)") }
        try await store.joinAll(rooms.map { ListsRoom(room: $0, name: SidebarListControllerTests.name(of: $0)) })
        let host = RoomListWindow(store: store)
        let list = host.list
        list.setDensity(.compact)
        list.links = Self.links
        await host.run { list.displayed.count == rooms.count && host.scheduler.state == .paused }
        let first = try #require(SidebarListControllerTests.drawn(list).first)
        list.select(first)
        let table = list.table
        list.footerHeight = 127
        host.window.setContentSize(NSSize(width: 183, height: 440))
        host.window.layoutIfNeeded()
        let top = table.rows(in: table.visibleRect).location
        #expect(abs(table.visibleRect.minY - table.rect(ofRow: top).minY) < 0.5)
        let scroll = try #require(table.enclosingScrollView)
        let visibleBottom = scroll.contentView.documentVisibleRect.maxY - scroll.contentInsets.bottom
        #expect(visibleBottom >= table.rect(ofRow: table.selectedRow).maxY)
        host.close()
        await store.release()
    }

    /// Reinstating the offscreen empty Starred hint must keep the visible
    /// conversation at its old position, including its native hit target.
    @Test func resizingAboveAScrolledListKeepsTheRoomsAligned() async throws {
        let store = try await ListsStore.make()
        let rooms = (0..<48).map { SidebarListControllerTests.id("press\($0)") }
        try await store.joinAll(rooms.map { ListsRoom(room: $0, name: SidebarListControllerTests.name(of: $0), members: [ListsStore.alice]) })
        let host = RoomListWindow(store: store)
        let list = host.list
        list.links = Self.links
        await host.run { list.displayed.count == rooms.count && host.scheduler.state == .paused }
        let table = list.table
        let chosen = list.displayed[24].id
        list.select(chosen)
        let first = try #require(list.row(of: chosen))
        table.scrollRowToVisible(table.numberOfRows - 1)
        table.scrollRowToVisible(first)
        host.window.layoutIfNeeded()
        let offset = table.rect(ofRow: first).minY - table.visibleRect.minY
        for height: CGFloat in [470, 710, 535, 720] {
            host.window.setContentSize(NSSize(width: 248, height: height))
            host.window.layoutIfNeeded()
            let index = try #require(list.row(of: chosen))
            #expect(list.rows.contains { $0.id == .hint(.favourites) } == (height >= 580))
            #expect(table.selectedRow == index)
            #expect(abs(table.rect(ofRow: index).minY - table.visibleRect.minY - offset) < 1)
            table.enumerateAvailableRowViews { view, row in
                #expect(abs(view.frame.minY - table.rect(ofRow: row).minY) < 1)
            }
        }
        host.close()
        await store.release()
    }

    /// The rooms.
    static let alpha = SidebarAddRowTests.alpha, beta = SidebarAddRowTests.beta, zed = SidebarAddRowTests.zed

    /// The list's row view for `id`, made if it is not loaded.
    static func view<View: NSTableRowView>(_ id: SidebarRowID, in list: RoomListViewController, as type: View.Type) throws -> View {
        let index = try #require(list.rows.firstIndex { $0.id == id })
        return try #require(list.table.rowView(atRow: index, makeIfNecessary: true) as? View)
    }

    static func height(of id: SidebarRowID, in list: RoomListViewController) throws -> CGFloat {
        list.table.rect(ofRow: try #require(list.rows.firstIndex { $0.id == id })).height
    }

    // MARK: Layout

    /// With links and conversations, the links come first, then the rule, then Favourites, listed although no
    /// conversation is a favourite, with no gap above its header and its hint under it; the sections follow as before.
    @Test func linksLeadHomeOverTheRuleAndAnEmptyFavourites() throws {
        let items = [try SidebarListTests.item("Alpha"), try SidebarListTests.item("Zed", section: .lowPriority)]

        let rows = SidebarLayout.rows(of: items, collapsed: [], selected: nil, filter: SidebarFilter(), links: Self.links)
        let headers = rows.compactMap { if case .header(let header) = $0 { header } else { nil } }

        #expect(
            rows.map(\.id) == [
                .link(.threads), .link(.draftsAndSent), .link(.directories), .divider, .header(.favourites), .hint(.favourites), .header(.rooms),
                .room(items[0].id, .rooms), .header(.lowPriority), .room(items[1].id, .lowPriority),
            ])
        #expect(headers.map(\.first) == [true, false, false])
        #expect(rows.map(\.section) == [nil, nil, nil, nil, .favourites, .favourites, .rooms, .rooms, .lowPriority, .lowPriority])
    }

    /// Favourites with a conversation lists it with no hint; folded away while empty, Favourites shows its header alone.
    @Test func theHintShowsOnlyUnderAnOpenEmptyFavourites() throws {
        let favourite = try SidebarListTests.item("Fave", section: .favourites)
        let room = try SidebarListTests.item("Alpha")

        let listed = SidebarLayout.rows(of: [favourite, room], collapsed: [], selected: nil, filter: SidebarFilter(), links: Self.links)
        let folded = SidebarLayout.rows(of: [room], collapsed: [.favourites], selected: nil, filter: SidebarFilter(), links: Self.links)

        #expect(listed.map(\.id).prefix(6) == [.link(.threads), .link(.draftsAndSent), .link(.directories), .divider, .header(.favourites), .room(favourite.id, .favourites)])
        #expect(!listed.contains { $0.id == .hint(.favourites) })
        #expect(folded.map(\.id).prefix(6) == [.link(.threads), .link(.draftsAndSent), .link(.directories), .divider, .header(.favourites), .header(.rooms)])
    }

    /// Filtering conversations must not hide account pages, even when there are no unread messages.
    @Test func filtersKeepLinksButANewAccountKeepsItsEmptyState() throws {
        let room = try SidebarListTests.item("Alpha", badge: .notify(.exact(1)))

        let empty = SidebarLayout.rows(of: [], collapsed: [], selected: nil, filter: SidebarFilter(), links: Self.links)
        let filtered = SidebarLayout.rows(of: [room], collapsed: [], selected: nil, filter: SidebarFilter(unread: true), links: Self.links)

        #expect(empty.isEmpty)
        let read = try SidebarListTests.item("Read")
        let none = SidebarLayout.rows(of: [read], collapsed: [], selected: nil, filter: SidebarFilter(unread: true), links: Self.links)
        #expect(none.map(\.id) == [.link(.threads), .link(.draftsAndSent), .link(.directories), .divider])
        #expect(filtered.map(\.id) == none.map(\.id) + [.header(.rooms), .room(room.id, .rooms)])
    }

    // MARK: Look

    /// A link is a compact row's 28 pt with Slack's 16 pt icon where a heading's icon sits, 6 pt down, and its name where
    /// a heading's name starts, in the rows' font and ink; VoiceOver reads it as a button named for its page. The rule's
    /// row is 24 pt with its 1 pt `listDivider` line 12 pt down and 12 pt in from either side, and VoiceOver passes it;
    /// the hint's row is 44 pt with its words 32 pt in and 4 pt down on two 19.5 pt lines, 20 pt clear of the trailing
    /// edge, read as text.
    @Test func theLinksTheRuleAndTheHintDrawInSlacksLook() async throws {
        let (window, store) = try await Self.scene()
        let list = window.list

        let heights = try [SidebarRowID.link(.threads), .divider, .hint(.favourites)].map { try Self.height(of: $0, in: list) }
        let link = try Self.view(.link(.directories), in: list, as: SidebarLinkRowView.self)
        let rule = try Self.view(.divider, in: list, as: SidebarDividerRowView.self)
        let hint = try Self.view(.hint(.favourites), in: list, as: SidebarHintRowView.self)
        link.layoutSubtreeIfNeeded()
        let appearance = DesignAppearance(link.effectiveAppearance, contrast: .standard)
        let style = link.titleStyle
        let width = rule.bounds.width
        window.close()
        await store.release()

        #expect(heights == [28, 24, 44])
        #expect(link.iconFrame == NSRect(x: 16, y: 6, width: 16, height: 16))
        #expect(link.titleFrame.minX == FabricMetric.listSectionLabel - SidebarRowMetrics.labelPadding)
        #expect(link.title == L10n.sidebarLinkDirectories())
        #expect(style.font == FabricFont.font(.listRow, list: .medium))
        #expect(style.colour == FabricColor.resolved(.listText, in: appearance).color && link.ink == style.colour)
        #expect(link.pressTarget.accessibilityRole() == .button && link.pressTarget.accessibilityLabel() == L10n.sidebarLinkDirectories())
        #expect(rule.ruleRect == NSRect(x: 12, y: 12, width: width - 24, height: 1))
        #expect(rule.ruleColour == FabricColor.resolved(.listDivider, in: appearance).color)
        #expect(!rule.isAccessibilityElement())
        #expect(hint.textRect == NSRect(x: 32, y: 4, width: hint.bounds.width - 52, height: 39))
        #expect(hint.words == L10n.sidebarFavouritesHint())
        #expect(hint.readTarget.accessibilityRole() == .staticText && hint.readTarget.accessibilityLabel() == L10n.sidebarFavouritesHint())
    }

    /// The link to the page that shows takes the selected pill, its words and icon in `listSelectedText`, and no hover;
    /// it recedes to the inactive pill while the window is not key, and drops it when the page goes.
    @Test func theCurrentLinkTakesTheSelectedPill() async throws {
        let (window, store) = try await Self.scene()
        let list = window.list
        let link = try Self.view(.link(.directories), in: list, as: SidebarLinkRowView.self)
        let appearance = DesignAppearance(link.effectiveAppearance, contrast: .standard)
        link.showHover(true)

        let hovered = link.showsHover
        list.currentLink = .directories
        let shown = (link.current, link.ink, link.showsHover, link.titleStyle.colour)
        list.windowKeyChanged(.notKey)
        let inactive = link.ink
        list.windowKeyChanged(.key)
        list.currentLink = nil
        let gone = (link.current, link.ink)
        window.close()
        await store.release()

        #expect(hovered)
        #expect(shown.0 && !shown.2)
        #expect(shown.1 == FabricColor.resolved(.listSelectedText, in: appearance).color && shown.3 == shown.1)
        #expect(inactive == FabricColor.resolved(.listSelectedInactiveText, in: appearance).color)
        #expect(!gone.0 && gone.1 == FabricColor.resolved(.listText, in: appearance).color)
    }

    // MARK: Keyboard and presses

    /// Down with no cursor stops on the first link, which draws the rows' ring and takes VoiceOver's focus; Down goes
    /// through the links and on past the rule to Favourites' header, and past the hint to Rooms'; Up comes back the same
    /// way; Return on a link and VoiceOver's press open its page.
    @Test func theArrowsStopOnTheLinksAndReturnOpensOne() async throws {
        let (window, store) = try await Self.scene()
        let list = window.list
        var opened: [SidebarLink] = []
        list.openLink = { opened.append($0) }
        _ = window.window.makeFirstResponder(list.table)
        let down = SidebarListControllerTests.arrow(NSDownArrowFunctionKey, 125), up = SidebarListControllerTests.arrow(NSUpArrowFunctionKey, 126)
        let before = window.poster.posts.count

        list.table.keyDown(with: down)
        let first = try Self.view(.link(.threads), in: list, as: SidebarLinkRowView.self)
        let onFirst = (list.focusedMark, first.keyboardFocused)
        let announced = window.poster.posts.dropFirst(before).contains {
            $0.notification == .focusedUIElementChanged && $0.element as AnyObject === first.pressTarget
        }
        var marks: [SidebarRowID?] = []
        for _ in 0..<4 {
            list.table.keyDown(with: down)
            marks.append(list.focusedMark)
        }
        for _ in 0..<2 {
            list.table.keyDown(with: up)
            marks.append(list.focusedMark)
        }
        let returned = list.openUnderCursor()
        let pressed = try Self.view(.link(.threads), in: list, as: SidebarLinkRowView.self).pressTarget.accessibilityPerformPress()
        window.close()
        await store.release()

        #expect(onFirst.0 == .link(.threads) && onFirst.1)
        #expect(announced)
        #expect(marks == [.link(.draftsAndSent), .link(.directories), .header(.favourites), .header(.rooms), .header(.favourites), .link(.directories)])
        #expect(returned && pressed)
        #expect(opened == [.directories, .threads])
    }

    /// The link itself is under any point of it, its icon and words being decoration, and it takes the first click on an
    /// inactive window, as Slack's links do. (A table's row views are its own subviews, so the hit points are in the
    /// table's space.)
    @Test func aLinkTakesTheFirstClickAnywhereOnIt() async throws {
        let (window, store) = try await Self.scene()
        let table = window.list.table
        let link = try Self.view(.link(.directories), in: window.list, as: SidebarLinkRowView.self)
        link.layoutSubtreeIfNeeded()

        let points = [NSPoint(x: link.titleFrame.midX, y: link.titleFrame.midY), NSPoint(x: link.iconFrame.midX, y: link.iconFrame.midY)]
        let hits = points.map { link.hitTest(link.convert($0, to: table)) }
        let takes = link.acceptsFirstMouse(for: nil)
        window.close()
        await store.release()

        #expect(hits.allSatisfy { $0 === link })
        #expect(takes)
    }

    /// Words in the find field take the links, the rule and the empty Favourites away with the rows they do not match,
    /// and they come back with them.
    @Test func findingTakesTheLinksAway() async throws {
        let (window, store) = try await Self.scene()
        let list = window.list

        SidebarFindTests.find("alp", in: list)
        let finding = list.rows.map(\.id)
        SidebarFindTests.find("", in: list)
        let cleared = list.rows.map(\.id).prefix(6)
        window.close()
        await store.release()

        #expect(finding == [.header(.rooms), .room(Self.alpha, .rooms)])
        #expect(cleared == [.link(.threads), .link(.draftsAndSent), .link(.directories), .divider, .header(.favourites), .hint(.favourites)])
    }

    // MARK: Drops

    /// A room dragged over the empty Favourites' hint lands at Favourites' end, the section's fill over its header and
    /// hint and no insertion line; dropped, the window hears the move into Favourites. The links and the rule take no
    /// drop.
    @Test func aRoomDroppedOnTheHintBecomesAFavourite() async throws {
        let (window, store) = try await Self.scene()
        let list = window.list
        list.rowsMayMove = { true }
        var drops: [SidebarDrop] = []
        list.onDrop = { drops.append($0) }
        let lift = try #require(SidebarListControllerTests.index(of: Self.alpha, in: .rooms, list))
        let writer = try #require(list.tableView(list.table, pasteboardWriterForRow: lift) as? NSPasteboardItem)
        let drag = ScriptedDrag()
        drag.source = list.table
        drag.draggingPasteboard.clearContents()
        drag.draggingPasteboard.writeObjects([writer])
        let hint = try #require(list.rows.firstIndex { $0.id == .hint(.favourites) })
        let header = try #require(list.rows.firstIndex { $0.id == .header(.favourites) })
        let rule = try #require(list.rows.firstIndex { $0.id == .divider })
        let link = try #require(list.rows.firstIndex { $0.id == .link(.directories) })

        let overRule = list.tableView(list.table, validateDrop: drag, proposedRow: rule, proposedDropOperation: .on)
        let overLink = list.tableView(list.table, validateDrop: drag, proposedRow: link, proposedDropOperation: .on)
        let overHint = list.tableView(list.table, validateDrop: drag, proposedRow: hint, proposedDropOperation: .on)
        let fill = (list.dropFeedback.target.isHidden, list.dropFeedback.target.frame)
        let line = list.dropFeedback.line.isHidden
        let section = list.table.rect(ofRow: header).union(list.table.rect(ofRow: hint))
        let dropped = list.tableView(list.table, acceptDrop: drag, row: hint, dropOperation: .on)
        list.endDrag()
        drag.release()
        window.close()
        await store.release()

        #expect(overRule.isEmpty && overLink.isEmpty)
        #expect(overHint == .move)
        #expect(!fill.0 && fill.1 == section, "\(fill.1) \(section)")
        #expect(line)
        #expect(dropped)
        #expect(drops == [SidebarDrop(room: Self.alpha, source: .rooms, target: .favourites, place: .end)])
    }
}
