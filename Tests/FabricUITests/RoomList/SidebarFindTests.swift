import AppKit
import FabricComponents
import FabricCore
import FabricPresentation
import FabricStrings
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// The sidebar's find field (C32), as Slack's sidebar find behaves on the reference Slack (2026-12-05): the words match
/// a conversation's name at a word's start, whatever their case, accents or width; the list narrows to the matches
/// with every section open; no match offers to search the account's messages instead;
/// Escape clears the words and keeps the field, Down takes the keyboard into the list, and another view forgets them.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct SidebarFindTests {
    /// The room `!name:example.org`.
    static func id(_ name: String) -> RoomId {
        try! RoomId("!\(name):example.org")
    }

    /// The rooms of the list's rows, top to bottom.
    static func drawn(_ list: RoomListViewController) -> [RoomId] {
        list.rows.compactMap { $0.item?.id }
    }

    /// Types `words` into the list's find field, as the field reports each change.
    static func find(_ words: String, in list: RoomListViewController) {
        list.findField.stringValue = words
        _ = list.findField.sendAction(list.findField.action, to: list.findField.target)
    }

    /// The empty find's state, while it shows.
    static func nothingFound(_ list: RoomListViewController) -> ContentStateView? {
        list.view.subviews.compactMap { $0 as? ContentStateView }.first { $0.accessibilityLabel() == L10n.listFindNothing() }
    }

    @Test func returnFindsAConversationBeyondTheFirstFiveHundredRooms() async throws {
        let store = try await ListsStore.make()
        let last = Self.id("zurich")
        var rooms = (0..<570).map { ListsRoom(room: Self.id("desk\($0)"), name: "Desk \($0)") }
        rooms.append(ListsRoom(room: last, name: "Weekends in Zürich"))
        try await store.joinAll(rooms)
        let window = RoomListWindow(store: store)
        let list = window.list
        var searches: [String] = []
        list.searchAccount = { searches.append($0) }
        await window.run { !list.displayed.isEmpty && window.scheduler.state == .paused }
        #expect(!window.shownRooms.contains(last))
        window.window.makeFirstResponder(list.findField)
        let editor = try #require(list.findField.currentEditor() as? NSTextView)
        editor.insertText("zurich", replacementRange: NSRange(location: NSNotFound, length: 0))
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        await window.run { window.shownRooms.contains(last) && window.scheduler.state == .paused }
        #expect(Self.drawn(list) == [last])
        #expect(window.opened == [OpenedRoom(room: last, origin: .keyboard)])
        #expect(searches.isEmpty)
        window.close()
        await store.release()
    }

    @Test func changingFindTextCancelsAnEarlyReturn() async throws {
        let store = try await ListsStore.make()
        try await store.joinAll((0..<80).map { ListsRoom(room: Self.id("desk\($0)"), name: "Desk \($0)") })
        let window = RoomListWindow(store: store)
        let list = window.list
        var searches: [String] = []
        list.searchAccount = { searches.append($0) }
        await window.run { !list.displayed.isEmpty && window.scheduler.state == .paused }
        window.window.makeFirstResponder(list.findField)
        Self.find("missing", in: list)
        #expect(list.findField.openMatch())
        Self.find("Desk 7", in: list)
        await window.run { list.displayed.count == 80 && window.scheduler.state == .paused }
        #expect(searches.isEmpty && window.opened.isEmpty)
        window.close()
        await store.release()
    }

    /// A name holds the words when they start one of its words: after its start or a character that is no letter of
    /// a cased script and no digit, so in a script written without spaces they may start anywhere.
    @Test(arguments: [
        ("design-reference", "ref", true), ("all-hands", "HANDS", true), ("design-reference", "sign", false), ("all-hands", "ands", false),
        ("Café Crème", "creme", true), ("Ｗｉｄｅ", "wide", true), ("東京タワー", "タワー", true), ("Room 12", "2", false), ("Room 12", "12", true),
        ("anything", "", true),
    ])
    func wordsMatchAtTheStartOfAWord(name: String, words: String, matches: Bool) {
        let locale = Locale(identifier: "en_US")

        let found = SidebarFind.matches(name, query: words, locale: locale)

        #expect(found == matches)
    }

    /// The words are what was typed without the spaces and new lines around it.
    @Test func wordsLoseTheSpaceAroundThem() {
        let typed = "  des \n"

        let words = SidebarFind.query(typed)

        #expect(words == "des")
    }

    /// Typing narrows the list to the matching conversations, even in a collapsed section, which opens while the field
    /// has words; clearing it brings every conversation back and the section closes again. Narrowing opens nothing.
    @Test func findNarrowsTheListAndClearingBringsItBack() async throws {
        let store = try await ListsStore.make()
        let design = Self.id("design"), hands = Self.id("hands"), random = Self.id("random")
        try await store.joinAll([
            ListsRoom(room: design, name: "design-reference"), ListsRoom(room: hands, name: "all-hands"), ListsRoom(room: random, name: "random"),
        ])
        let window = RoomListWindow(store: store)
        let list = window.list
        await window.run { list.displayed.count == 3 && window.scheduler.state == .paused }
        list.toggleAllSidebarSections()
        await window.run { Self.drawn(list).count < 3 && window.scheduler.state == .paused }
        let collapsed = Self.drawn(list)
        let opened = window.opened

        Self.find("ref", in: list)
        await window.run { window.scheduler.state == .paused }
        let narrowed = Self.drawn(list)
        Self.find("HANDS", in: list)
        await window.run { window.scheduler.state == .paused }
        let other = Self.drawn(list)
        Self.find("", in: list)
        await window.run { window.scheduler.state == .paused }
        let cleared = (rooms: Self.drawn(list), words: list.findText)
        list.toggleAllSidebarSections()
        await window.run { window.scheduler.state == .paused }
        let reopened = Set(Self.drawn(list))
        let openedSince = window.opened
        window.close()
        await store.release()

        #expect(narrowed == [design])
        #expect(other == [hands])
        #expect(collapsed.count < 3)
        #expect(cleared.rooms == collapsed && cleared.words.isEmpty)
        #expect(reopened == [design, hands, random])
        #expect(openedSince == opened)
    }

    /// Opening a distant room and clearing a search both reveal it. A refresh of the same selection
    /// must still leave the person free to scroll back to the top.
    @Test func navigationRevealsTheSelectionWithoutPinningIt() async throws {
        let store = try await ListsStore.make()
        try await store.joinAll((0..<24).map { ListsRoom(room: Self.id("room-\($0)"), name: "Room \($0)") })
        let window = RoomListWindow(store: store)
        let list = window.list
        window.window.setContentSize(CGSize(width: 260, height: 480))
        await window.run { Self.drawn(list).count == 24 && window.scheduler.state == .paused }
        let scroll = try #require(list.table.enclosingScrollView)
        let clip = scroll.contentView
        let room = try #require(Self.drawn(list).last)
        let row = try #require(list.row(of: room))
        let bottom = list.table.rect(ofRow: row).maxY

        list.select(room)
        let afterJump = clip.documentVisibleRect.maxY
        list.footerHeight = 80
        let afterFooter = clip.documentVisibleRect.maxY
        Self.find("zzqx", in: list)
        Self.find("", in: list)
        let afterClear = clip.documentVisibleRect.maxY
        clip.scroll(to: .zero)
        scroll.reflectScrolledClipView(clip)
        list.select(room)
        let afterRefresh = clip.documentVisibleRect.minY
        window.close()
        await store.release()

        #expect(afterJump >= bottom)
        #expect(afterFooter >= bottom)
        #expect(afterClear >= bottom)
        #expect(afterRefresh == 0)
    }

    /// No match shows Slack's empty find, whose button searches the account's messages for the words; a window that
    /// cannot search offers no button.
    @Test func noMatchOffersToSearchTheAccount() async throws {
        let store = try await ListsStore.make()
        try await store.joinAll([ListsRoom(room: Self.id("design"), name: "design-reference")])
        let window = RoomListWindow(store: store)
        let list = window.list
        var searched: [String] = []
        list.searchAccount = { searched.append($0) }
        await window.run { list.displayed.count == 1 && window.scheduler.state == .paused }

        Self.find("zzqx", in: list)
        await window.run { Self.nothingFound(list) != nil }
        let button = Self.nothingFound(list)?.subviews.compactMap { $0 as? SidebarOutlinedButton }.first
        let heading = Self.nothingFound(list)?.subviews.compactMap { $0 as? NSTextField }.first
        button?.performClick(nil)
        #expect(list.findText.isEmpty && list.findField.stringValue.isEmpty)
        Self.find("zzqx", in: list)
        #expect(list.findField.openMatch())
        list.searchAccount = nil
        Self.find("zzqy", in: list)
        await window.run { Self.nothingFound(list)?.subviews.contains { $0 is NSButton } == false }
        let unsearchable = Self.nothingFound(list)
        window.close()
        await store.release()

        #expect(heading?.maximumNumberOfLines == 0)
        #expect(button?.title == L10n.listFindSearch(scope: list.workspaceName ?? L10n.railHome()))
        #expect(searched == ["zzqx", "zzqx"])
        #expect(unsearchable != nil)
    }

    @Test func aMissInDMsSearchesMessagesWithoutOpeningTheFirstUnfilteredDM() async throws {
        let store = try await ListsStore.make()
        try await store.joinAll([ListsRoom(room: Self.id("ava"), name: "Ava", members: [ListsStore.alice])])
        try await store.syncGlobalAccountData(type: "m.direct", content: #"{"@alice:example.org":["!ava:example.org"]}"#)
        let window = RoomListWindow(store: store)
        let list = window.list
        var submitted: [String] = []
        list.searchAccount = { submitted.append($0) }
        window.model.setFilter(.people)
        await window.run { list.scope == .directMessages && window.scheduler.state == .paused }

        Self.find("train", in: list)
        window.window.contentView?.layoutSubtreeIfNeeded()
        #expect(Self.drawn(list).isEmpty)
        #expect(list.directMatch == nil && Self.nothingFound(list) != nil)
        #expect(list.findField.openMatch())
        #expect(submitted == ["train"] && window.opened.isEmpty)
        #expect(Self.drawn(list) == [Self.id("ava")] && list.findField.stringValue.isEmpty)
        window.close()
        await store.release()
    }

    /// Escape in the field clears its words and brings the list back with the keyboard still in the field; Down takes
    /// the keyboard into the list, its cursor on the first section's header.
    @Test func escapeClearsTheFieldAndDownEntersTheList() async throws {
        let store = try await ListsStore.make()
        let design = Self.id("design"), random = Self.id("random")
        try await store.joinAll([ListsRoom(room: design, name: "design-reference"), ListsRoom(room: random, name: "random")])
        let window = RoomListWindow(store: store)
        let list = window.list
        let field = list.findField
        await window.run { list.displayed.count == 2 && window.scheduler.state == .paused }
        _ = window.window.makeFirstResponder(field)
        let editor = try #require(field.currentEditor() as? NSTextView)

        editor.insertText("ref", replacementRange: NSRange(location: NSNotFound, length: 0))
        await window.run { Self.drawn(list) == [design] && window.scheduler.state == .paused }
        editor.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        await window.run { Self.drawn(list).count == 2 && window.scheduler.state == .paused }
        let escaped = (words: field.stringValue, editing: field.currentEditor() != nil, ring: field.keyboardFocused)
        editor.doCommand(by: #selector(NSResponder.moveDown(_:)))
        await window.run { window.scheduler.state == .paused }
        let entered = (list: list.table.hasKeyboardFocus, header: list.focusedHeader, first: list.rows.first?.id)
        window.close()
        await store.release()

        #expect(escaped.words.isEmpty && escaped.editing && escaped.ring)
        #expect(entered.list && entered.header.map { SidebarRowID.header($0) } == entered.first)
    }

    /// A filter can take the open room out of the list. Down must put the cursor on the
    /// visible result without opening it, even in DMs where there are no section headers.
    @Test(arguments: [false, true])
    func downAndReturnUseTheVisibleMatch(direct: Bool) async throws {
        let store = try await ListsStore.make()
        let ava = Self.id("ava"), ben = Self.id("ben")
        try await store.joinAll([
            ListsRoom(room: ava, name: "Ava", members: [ListsStore.alice]),
            ListsRoom(room: ben, name: "Ben", members: [ListsStore.bob]),
        ])
        if direct {
            try await store.syncGlobalAccountData(
                type: "m.direct", content: #"{"@alice:example.org":["!ava:example.org"],"@bob:example.org":["!ben:example.org"]}"#)
        }
        let window = RoomListWindow(store: store)
        let list = window.list
        if direct { window.model.setFilter(.people) }
        await window.run { Self.drawn(list).count == 2 && window.scheduler.state == .paused }
        list.select(ben)
        let field = list.findField
        _ = window.window.makeFirstResponder(field)
        let editor = try #require(field.currentEditor() as? NSTextView)
        editor.insertText("av", replacementRange: NSRange(location: NSNotFound, length: 0))
        await window.run { window.scheduler.state == .paused }
        editor.doCommand(by: #selector(NSResponder.moveDown(_:)))
        if direct {
            #expect(list.table.hasKeyboardFocus == false)
            #expect(list.directMatch == ava)
            #expect(Self.drawn(list) == [ava])
            window.window.layoutIfNeeded()
            let row = try #require(list.table.rowView(atRow: 0, makeIfNecessary: true) as? RoomListRowView)
            let point = row.convert(NSPoint(x: 100, y: row.bounds.midY), to: nil)
            let hit = try #require(window.window.contentView?.hitTest(point))
            #expect(hit is SearchSuggestionControl)
            #expect(row.pressTarget.accessibilityLabel()?.contains("Ava") == true)
            let down = try SearchRecentCrossTests.event(.leftMouseDown, at: point, in: window.window)
            #expect(list.table.validateProposedFirstResponder(hit, for: down))
            hit.mouseDown(with: down)
            hit.mouseUp(with: try SearchRecentCrossTests.event(.leftMouseUp, at: .zero, in: window.window))
            #expect(window.opened.isEmpty)
            editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
            #expect(Self.drawn(list).count == 2 && field.stringValue.isEmpty)
            editor.doCommand(by: #selector(NSResponder.moveDown(_:)))
            #expect(list.table.hasKeyboardFocus)
            list.stepShortcutCursor(.down)
            list.stepShortcutCursor(.up)
        } else {
            #expect(Self.drawn(list) == [ava])
            #expect(list.table.hasKeyboardFocus)
            #expect(list.rowUnderShortcutCursor?.item?.id == ava)
            list.stepShortcutCursor(.down)
            #expect(window.opened.isEmpty)
            #expect(list.openUnderCursor())
        }
        #expect(window.opened == [OpenedRoom(room: ava, origin: .keyboard)])
        _ = window.window.makeFirstResponder(field)
        let again = try #require(field.currentEditor() as? NSTextView)
        Self.find("av", in: list)
        again.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        #expect(window.opened.map(\.room) == [ava, ava])
        window.close()
        await store.release()
    }

    /// Another view's rows forget the words: the DMs view opens with an empty "Find a DM…".
    @Test func anotherViewForgetsTheWords() async throws {
        let store = try await ListsStore.make()
        try await store.joinAll([ListsRoom(room: Self.id("design"), name: "design-reference")])
        let window = RoomListWindow(store: store)
        let list = window.list
        await window.run { list.displayed.count == 1 && window.scheduler.state == .paused }
        Self.find("ref", in: list)
        await window.run { window.scheduler.state == .paused }

        window.model.setFilter(.people)
        await window.run { list.scope == .directMessages && window.scheduler.state == .paused }
        let shown = (typed: list.findField.stringValue, words: list.findText, placeholder: list.findField.placeholderString)
        window.close()
        await store.release()

        #expect(shown.typed.isEmpty && shown.words.isEmpty && shown.placeholder == L10n.listFindDirectMessage())
    }
}
