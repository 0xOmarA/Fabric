import AppKit
import FabricCore
import FabricPresentation
import FabricRuntime
import FabricSearch
import FabricStrings
import FabricTestScratchTesting
import FabricTestTime
import Foundation
import Synchronization
import Testing

@testable import FabricUI

/// Search's suggestions panel and its results list under the pointer and the keyboard (hover batch B17; DESIGN 3.6.2 to
/// 3.6.6, C63, C64, C67): the panel over the window's shell as the field places it, the results list over a real account
/// store. The panel's and the list's hover go through the shared tracker, whose pointer a test sets
/// (`HoverTracker.pointerSource`); buttons and links take the pointer as AppKit tracks it (`PointerPath`).
@MainActor
@Suite(.serialized, .scratchDirectory)
struct SearchPointerTests {
    /// Twenty typed suggestions: the query row, then conversations, more than the panel's 480 pt hold.
    static func typed(_ count: Int = 20) throws -> SearchSuggestionsContent {
        let conversations = try (1..<count).map { index in
            SearchSuggestion.conversation(
                SearchConversation(
                    room: try RoomId("!room\(index):example.org"), name: "noor \(index)", mark: .publicRoom, line: .members(3), membership: .joined,
                    encrypted: false))
        }
        return .typing([.query("noor")] + conversations)
    }

    /// The pointer over a row selects it (Slack's `search/007`), so Return acts on what it chose; moving on selects the
    /// next one; leaving keeps the keyboard's selection and takes the hand away; rows rebuilt under a resting pointer
    /// (typing) keep the keyboard's selection; a scroll under a resting pointer selects the row now under it.
    @Test func thePointerSelectsTheRowUnderIt() throws {
        // Arrange
        let bench = try PanelBench()
        bench.panel.show(try Self.typed(), selection: 0)
        bench.layout()
        let rows = bench.rows

        // Act
        bench.point(at: try checked(3, of: rows, "the suggestion rows"))
        let overFourth = (bench.panel.selection, bench.panel.pointerCursor.shown)
        bench.point(at: try checked(1, of: rows, "the suggestion rows"))
        let overSecond = (bench.panel.selection, bench.selectedRows)
        bench.leave()
        let after = (bench.panel.selection, bench.panel.pointerCursor.shown)
        bench.point(at: try checked(2, of: bench.rows, "the suggestion rows"))
        bench.panel.show(try Self.typed(19), selection: 0)
        bench.layout()
        let rebuilt = bench.panel.selection
        let third = try checked(2, of: bench.rows, "the rebuilt suggestion rows")
        bench.point(at: third)
        let resting = third.convert(CGPoint(x: 60, y: 16), to: nil)
        bench.pointer = resting
        bench.panel.hover.recompute(.move)
        try bench.scroll(by: 2 * SearchSuggestionsView.rowHeight)
        let afterScroll = bench.panel.selection
        let underPointer = bench.rows.firstIndex { $0.convert($0.bounds, to: nil).contains(resting) }
        bench.close()

        // Assert
        #expect(overFourth.0 == 3 && overFourth.1 == .pointingHand, "\(overFourth)")
        #expect(overSecond.0 == 1 && overSecond.1 == [1], "only the row under the pointer is selected: \(overSecond)")
        #expect(after.0 == 1 && after.1 == nil, "\(after)")
        #expect(rebuilt == 0, "rows rebuilt under a resting pointer took the selection: \(rebuilt)")
        #expect(underPointer == 4 && afterScroll == 4, "after the scroll: \(afterScroll), under the pointer \(String(describing: underPointer))")
    }

    /// Recent Photos: each tile names its sender in a tooltip (the VoiceOver words) and shows the hand; Show More is the
    /// shared link (the hand, the first click); the arrows stop on it between the last conversation and the photos, and
    /// Return there grows the section and puts the keyboard on the first photo.
    @Test func showMoreIsAKeyboardStopAndTheTilesNameTheirSender() throws {
        // Arrange
        let field = NSSearchField()
        let controller = SearchFieldController(field: field)
        let panel = controller.suggestions
        let window = PanelBench.window()
        window.contentView?.addSubview(panel)
        panel.frame = CGRect(x: 40, y: 40, width: 600, height: 400)
        panel.photosAvailable = 12
        let photos = try (0..<6).map { index in
            SearchPhoto(event: try EventId("$photo\(index)"), room: try RoomId("!photos:example.org"), sender: SearchSender(user: nil, name: "Ava Chen"), media: nil)
        }
        let recent = SearchConversation(room: try RoomId("!general:example.org"), name: "general", mark: .publicRoom, line: .members(3), membership: .joined, encrypted: false)
        panel.show(.recents([recent], photos: photos, photosExpanded: false), selection: 0)
        panel.layoutSubtreeIfNeeded()
        let link = try #require(panel.showMoreLink as? ContentLinkButton)
        let tiles = PanelBench.descendants(of: try #require(panel.photosRow)).compactMap { $0 as? PressableView }

        // Act
        let linkHand = link.pointerHand.shape(at: link.convert(CGPoint(x: link.bounds.midX, y: link.bounds.midY), to: nil))
        let tipsAndHands = tiles.map { tile in
            (tile.toolTip, panel.hover.element(tile.convert(CGPoint(x: tile.bounds.midX, y: tile.bounds.midY), to: nil)))
        }
        controller.move(by: 1)
        let fromRow = (panel.showMoreFocused, panel.photoFocus, link.layer?.borderWidth)
        controller.move(by: 1)
        let toPhotos = (panel.showMoreFocused, panel.photoFocus)
        controller.move(by: -1)
        let backUp = panel.showMoreFocused
        controller.move(by: -1)
        let toRow = (panel.showMoreFocused, panel.selection, link.layer?.borderWidth)
        controller.move(by: 1)
        controller.confirm()
        let grown = controller.photosExpanded
        window.close()

        // Assert
        #expect(linkHand == .pointingHand && link.acceptsFirstMouse(for: nil))
        #expect(tipsAndHands.count == 6)
        #expect(tipsAndHands.allSatisfy { $0.0 == L10n.searchPhotoFrom(sender: UserText("Ava Chen")) }, "\(tipsAndHands.map(\.0))")
        #expect(zip(tipsAndHands, photos).allSatisfy { $0.1 == .photo($1.event) })
        #expect(fromRow.0 && fromRow.1 == nil && fromRow.2 == 2, "\(fromRow)")
        #expect(!toPhotos.0 && toPhotos.1 == 0, "\(toPhotos)")
        #expect(backUp)
        #expect(!toRow.0 && toRow.1 == 0 && toRow.2 == 0, "\(toRow)")
        #expect(grown)
    }

    /// The server row is reached by the arrows like any result (3.6.6): ↓ from the last card selects it, its button shows
    /// the keyboard's ring, and Return presses it, which asks the server once; under the pointer the button fills
    /// `rowHover` and shows the hand, and the fill goes when the pointer leaves.
    @Test func theServerRowIsReachedByTheArrowsAndLightsUnderThePointer() async throws {
        // Arrange
        let store = try await ListsStore.make()
        let room = try RoomId("!server:example.org")
        try await store.join(room, name: "Server", members: [ListsStore.alice])
        _ = try await store.syncLimited([ListsMessage("$new", in: room, body: "budget review", at: 1_700_000_200_000)], prevBatch: "earlier")
        let frames = HandFrameSource()
        let scheduler = FrameScheduler(source: frames)
        let results = SearchResultsViewController(account: ListsStore.account, scheduler: scheduler, open: { _ in })
        let window = SideListsTests.window(for: results)
        let source = StoringServerSearch(store: store, message: ListsMessage("$old", in: room, body: "budget plan", at: 1_700_000_100_000))
        let search = SearchModel(
            session: SearchSession(readers: store.readers, damage: ListsIgnoredDamage()), server: .available(FixedRoomsStarter(source: source, rooms: [room], readers: store.readers)))
        results.server = .full(server: "example.org")
        results.show(search)
        search.query("budget", scope: .account)
        await frames.run { results.displayed.count == 1 && scheduler.state == .paused }
        results.view.layoutSubtreeIfNeeded()
        let button = results.serverButton
        let pointer = PointerPath(window: window)
        let centre = button.convert(CGPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)

        // Act
        let rest = button.layer?.backgroundColor
        pointer.move(to: centre)
        let hovered = (button.layer?.backgroundColor, button.pointerHand.shape(at: centre))
        pointer.move(to: CGPoint(x: 5, y: 5))
        let left = button.layer?.backgroundColor
        let card = results.items.firstIndex { if case .message = $0 { true } else { false } }
        results.table.selectRowIndexes(IndexSet(integer: card ?? 0), byExtendingSelection: false)
        try PanelBench.pressDown(in: results.table)
        let selected = results.table.selectedRow
        let isServerRow = results.items.indices.contains(selected) && { if case .serverRow = results.items[selected] { true } else { false } }()
        let ring = (button.layer?.borderWidth, button.keyboardChosen)
        guard isServerRow else {
            Issue.record("↓ from row \(String(describing: card)) selected row \(selected): \(results.items.map { String("\($0)".prefix(14)) })")
            window.close()
            await store.release()
            return
        }
        results.insertNewline(nil)
        await frames.run { results.displayed.count == 2 && scheduler.state == .paused }
        let requests = source.requests
        window.close()
        await store.release()

        // Assert
        let appearance = DesignAppearance(button.effectiveAppearance)
        let rowHover = ContentButtonLook.fill(of: .outlined, in: .hovered, appearance: appearance)?.cgColor
        #expect(rest == NSColor.clear.cgColor || rest.map { NSColor(cgColor: $0)?.alphaComponent == 0 } == true, "\(String(describing: rest))")
        #expect(hovered.0 == rowHover && hovered.1 == .pointingHand, "\(hovered)")
        #expect(left == rest, "kept a look after the pointer left: \(String(describing: left))")
        #expect(isServerRow, "↓ from the last card selected row \(selected): \(results.items.map { "\($0)".prefix(12) })")
        #expect(ring.0 == 2 && ring.1, "\(ring)")
        #expect(requests == 1)
    }

    /// "Search isn't available right now.": the arrows reach its row, its Try Again shows the keyboard's ring, and
    /// Return runs the query again (the index answering this time, its result listed).
    @Test func tryAgainIsReachedFromTheKeyboard() async throws {
        // Arrange
        let failing = FlakySearchSwitch()
        let rig = try await SearchResultsBehaviourTests.results { FlakySearch(inner: $0, failing: failing) }
        let results = rig.results
        failing.fails = true
        results.search("alpha", scope: .everywhere)
        await rig.frames.run { results.items.contains { if case .unavailable = $0 { true } else { false } } && rig.scheduler.state == .paused }

        // Act
        try PanelBench.pressDown(in: results.table)
        let selected = results.table.selectedRow
        let row = selected >= 0 ? results.table.rowView(atRow: selected, makeIfNecessary: true) as? SearchUnavailableRowView : nil
        let ring = row?.retry.layer?.borderWidth
        guard row != nil else {
            Issue.record("↓ selected row \(selected): \(results.items.map { String("\($0)".prefix(14)) })")
            rig.window.close()
            await rig.store.release()
            return
        }
        failing.fails = false
        results.insertNewline(nil)
        await rig.frames.run { results.displayed.count == 1 && rig.scheduler.state == .paused }
        let listed = results.displayed.map(\.hit.event)
        rig.window.close()
        await rig.store.release()

        // Assert
        #expect(row != nil, "↓ did not reach the unavailable row: \(selected)")
        #expect(ring == 2)
        #expect(listed == [try EventId("$alpha")])
    }
}

/// Whether `FlakySearch` fails.
final class FlakySearchSwitch: Sendable {
    /// Whether the next first page fails.
    private let failing = Mutex(false)

    /// Whether the next first page fails.
    var fails: Bool {
        get { failing.withLock { $0 } }
        set { failing.withLock { $0 = newValue } }
    }
}

/// A search whose first page fails while its switch says so.
struct FlakySearch: SearchQuerying {
    /// The store's search.
    let inner: SearchSession
    /// The switch.
    let failing: FlakySearchSwitch

    /// The first page, or the failure.
    func firstPage(_ query: SearchQuery) async throws(SearchFailure) -> SearchOutcome {
        guard !failing.fails else {
            throw .indexDamaged
        }
        return try await inner.firstPage(query)
    }

    /// The next page.
    func nextPage(_ query: SearchQuery, after cursor: SearchCursor) async throws(SearchFailure) -> SearchOutcome {
        try await inner.nextPage(query, after: cursor)
    }
}

/// The suggestions panel over the window's shell, as the field places it over the window's content, with the pointer
/// its tracker reads.
@MainActor
final class PanelBench {
    let shell: ShellRootController
    let window: NSWindow
    let panel = SearchSuggestionsView()
    /// Where the pointer is, in window coordinates; nil outside the window.
    var pointer: CGPoint?

    init() throws {
        (shell, window) = FieldCoverTests.shell()
        let host = try #require(window.contentView)
        host.addSubview(panel, positioned: .above, relativeTo: nil)
        panel.frame = CGRect(x: 300, y: host.isFlipped ? 60 : host.bounds.height - 60 - SearchSuggestionsView.maximumHeight, width: 600, height: SearchSuggestionsView.maximumHeight)
        panel.hover.pointerSource = { [weak self] in self?.pointer }
        panel.pointerCursor.show = { _ in }
    }

    /// A borderless window that is never shown.
    static func window() -> NSWindow {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        return window
    }

    func layout() {
        panel.layoutSubtreeIfNeeded()
    }

    /// The selectable rows, top to bottom.
    var rows: [SearchSuggestionRowView] {
        Self.descendants(of: panel).compactMap { $0 as? SearchSuggestionRowView }.sorted { $0.frame.minY < $1.frame.minY }
    }

    /// The rows drawn selected, by their place.
    var selectedRows: [Int] {
        rows.enumerated().filter(\.element.selected).map(\.offset)
    }

    /// Moves the pointer to the middle of `row` and lets the tracker decide.
    func point(at row: NSView) {
        pointer = row.convert(CGPoint(x: row.bounds.midX, y: row.bounds.midY), to: nil)
        panel.hover.recompute(.move)
    }

    /// The pointer leaves the panel.
    func leave() {
        pointer = CGPoint(x: 5, y: 5)
        panel.hover.recompute(.exit)
    }

    /// Scrolls the panel's rows down by `distance` under the resting pointer.
    func scroll(by distance: CGFloat) throws {
        let scroller = try #require(Self.descendants(of: panel).compactMap { $0 as? NSScrollView }.first)
        scroller.contentView.scroll(to: CGPoint(x: 0, y: scroller.contentView.bounds.minY + distance))
        scroller.reflectScrolledClipView(scroller.contentView)
        layout()
    }

    /// Hands `table` the ↓ key, as AppKit hands the key view a key down (nothing is posted to the system).
    static func pressDown(in table: NSTableView) throws {
        table.keyDown(with: try SettingsPaneListLookTests.arrow(.downArrow))
    }

    /// Every view under `view`, itself included.
    static func descendants(of view: NSView) -> [NSView] {
        [view] + view.subviews.flatMap { descendants(of: $0) }
    }

    func close() {
        window.close()
    }
}
