import AppKit
import FabricComponents
import FabricCore
import FabricPresentation
import FabricStrings
import FabricSync
import FabricTestScratchTesting
@testable import FabricUI
import Foundation
import Testing

/// Who has read a message, all of them (owner R4, 2026-11-17): the Seen by list of a message's More actions menu names
/// twenty people and then offers "Show All 76", which opens the Seen by sheet with everyone newest first, each with "at"
/// a time where their read position is the message itself and "by" a time where it is a later one, under "Read up to
/// this message or later.". A large room's list loads in pages of 200 with "Showing 200 of 450" and Load More; Return
/// on a person and a click on them open their profile card. Before, the list ended in "and 56 more", a row that could
/// not be chosen, and nobody past the twentieth could be found.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct SeenBySheetTests {
    /// Over a real store: 76 people read the account's message a minute apart, 40 of them with their position on it and
    /// 36 on a later message. The menu's list names twenty and ends in "Show All 76", which can be chosen; choosing it
    /// opens the sheet, which holds all 76, newest receipt first, each with "at" or "by" as their position says, and
    /// nobody else.
    @Test func showAllOpensTheSheetWithEveryReaderAndTrueTimes() async throws {
        // Arrange
        let store = try await ListsStore.make()
        let room = try RoomId("!many:example.org")
        let readers = try (0..<76).map { try UserId("@reader\($0):example.org") }
        try await store.join(room, name: "Many", members: readers)
        try await store.sync([
            ListsMessage("$m1", in: room, from: ListsStore.me, body: "mine", at: 1_700_000_100_000),
            ListsMessage("$later", in: room, from: readers[0], body: "later", at: 1_700_000_200_000),
        ])
        for (index, reader) in readers.enumerated() {
            try await store.receipt(room, from: reader, at: index < 40 ? "$m1" : "$later", readAt: 1_700_000_300_000 + Int64(index) * 60_000)
        }
        let window = TimelineWindow(store: store)
        _ = await window.show(room)
        var held: SeenBySheetController?
        window.timeline.showsSeenBy = { held = $0 }

        // Act
        let menu = try #require(window.timeline.messageMenu(of: .item(.event(try EventId("$m1")))))
        await window.timeline.tasks.untilRunning(atMost: 0)
        let list = try #require(MessageMenuReceiptsTests.lastSection(of: menu).last?.submenu)
        let showAll = try #require(list.items.last)
        let showAllWords = Self.plain(showAll.title)
        let showAllActs = showAll.isEnabled && showAll.action != nil
        list.performActionForItem(at: list.items.count - 1)
        await window.timeline.tasks.untilRunning(atMost: 0)
        let sheet = try #require(held)
        _ = sheet.view
        sheet.table.reloadData()
        let rows = (0..<sheet.table.numberOfRows).map { sheet.rowWords($0) }
        let title = sheet.sheet?.titleLabel.stringValue
        let footerShown = !sheet.loadMoreButton.isHidden
        window.close()
        await store.release()

        // Assert
        let times = MessageMenuReceiptsTests.listsTimes
        let expected = (0..<76).reversed().map { index -> String in
            let moment = times.moment(of: ServerInstant(milliseconds: 1_700_000_300_000 + Int64(index) * 60_000))
            return (index < 40 ? "at " : "by ") + moment
        }
        #expect(list.items.filter { $0.representedObject is SeenByPerson }.count == 20)
        #expect(showAllWords == "Show All 76" && showAllActs)
        #expect(title == L10n.actionsMenuSeenBy(count: 76))
        #expect(sheet.total == 76 && sheet.readers.count == 76)
        #expect(sheet.readers.map(\.reader.user) == readers.reversed())
        #expect(rows.map { Self.plain($0.time) } == expected)
        #expect(!sheet.readers.contains { $0.reader.user == ListsStore.me })
        #expect(!footerShown)
    }

    /// 450 readers load in pages of 200 from the order taken when the sheet opens: the first page shows "Showing 200 of
    /// 450" and Load More; each Load More names the next 200 of that order; the last page leaves no count and no Load
    /// More.
    @Test func aLargeListLoadsInPagesWithItsCount() async throws {
        // Arrange
        let source = try Readers(count: 450)
        let sheet = SeenBySheetController(count: 450, times: MessageMenuReceiptsTests.listsTimes, today: .unknown, source: source.source)
        _ = sheet.view

        // Act
        await sheet.open()
        let first = (sheet.table.numberOfRows, Self.plain(sheet.showing.stringValue), sheet.loadMoreButton.isHidden)
        await sheet.loadMore()
        let second = (sheet.table.numberOfRows, Self.plain(sheet.showing.stringValue))
        await sheet.loadMore()
        let last = (sheet.table.numberOfRows, sheet.showing.isHidden, sheet.loadMoreButton.isHidden)
        await sheet.loadMore()

        // Assert
        #expect(first.0 == 200 && first.1 == "Showing 200 of 450" && !first.2)
        #expect(second.0 == 400 && second.1 == "Showing 400 of 450")
        #expect(last.0 == 450 && last.1 && last.2)
        #expect(source.named == [0, 200, 400])
    }

    /// A receipt that arrives between two pages (a new reader at the top of the order) neither lists anyone twice nor
    /// skips anyone: the second page continues the order taken when the sheet opened, and the sheet says "1 more since
    /// you opened this" with Reload, which takes the order again with the new reader first.
    @Test func aReceiptBetweenPagesListsNobodyTwiceAndIsSaid() async throws {
        // Arrange
        let source = try Readers(count: 300)
        let sheet = SeenBySheetController(count: 300, times: MessageMenuReceiptsTests.listsTimes, today: .unknown, source: source.source)
        _ = sheet.view
        await sheet.open()

        // Act
        source.readers.insert(MessageReader(user: try UserId("@newcomer:example.org"), readAt: nil), at: 0)
        await sheet.loadMore()
        let users = sheet.readers.map(\.reader.user)
        let said = (Self.plain(sheet.showing.stringValue), sheet.reloadButton.isHidden)
        await sheet.open()
        let reloaded = (sheet.total, sheet.readers.first?.reader.user.rawValue)

        // Assert
        #expect(users.count == 300 && Set(users).count == 300)
        #expect(users == source.readers.dropFirst().map(\.user))
        #expect(said.0 == "1 more since you opened this" && !said.1)
        #expect(reloaded.0 == 301 && reloaded.1 == "@newcomer:example.org")
    }

    /// Over a real store, the owner's report on Show All (2026-11-18, row B38): 25 people read the account's message and
    /// all of them fit the sheet's first page. A reader who moves on to a later message is no one new and is not said; a
    /// 26th reader whose receipt is stored while the sheet is open is said at once, "1 more since you opened this" with
    /// Reload, and the list under the pointer stays as it was. Reload lists the newcomer first. Before, the sheet looked
    /// for new readers only after it named a page, so with one page nobody who came later was ever said or listed.
    @Test func aReaderWhoArrivesWhileTheFirstPageIsOpenIsSaid() async throws {
        // Arrange
        let store = try await ListsStore.make()
        let room = try RoomId("!few:example.org")
        let readers = try (0..<25).map { try UserId("@reader\($0):example.org") }
        let newcomer = try UserId("@newcomer:example.org")
        try await store.join(room, name: "Few", members: readers + [newcomer])
        try await store.sync([
            ListsMessage("$m1", in: room, from: ListsStore.me, body: "mine", at: 1_700_000_100_000),
            ListsMessage("$later", in: room, from: readers[0], body: "later", at: 1_700_000_200_000),
        ])
        for (index, reader) in readers.enumerated() {
            try await store.receipt(room, from: reader, at: "$m1", readAt: 1_700_000_300_000 + Int64(index) * 1_000)
        }
        let window = TimelineWindow(store: store)
        _ = await window.show(room)
        var held: SeenBySheetController?
        window.timeline.showsSeenBy = { held = $0 }
        let menu = try #require(window.timeline.messageMenu(of: .item(.event(try EventId("$m1")))))
        await window.timeline.tasks.untilRunning(atMost: 0)
        let list = try #require(MessageMenuReceiptsTests.lastSection(of: menu).last?.submenu)
        list.performActionForItem(at: list.items.count - 1)
        await window.timeline.tasks.untilRunning(atMost: 0)
        let sheet = try #require(held)
        _ = sheet.view
        let opened = (sheet.readers.map(\.reader.user), sheet.showing.isHidden, sheet.reloadButton.isHidden, sheet.loadMoreButton.isHidden)

        // Act
        let looked = sheet.looksAfterMoves
        try await store.receipt(room, from: readers[3], at: "$later", readAt: 1_700_000_400_000)
        await sheet.untilLooked(past: looked)
        let afterMove = (sheet.newSince, sheet.showing.isHidden, sheet.reloadButton.isHidden)
        let movedLooks = sheet.looksAfterMoves
        try await store.receipt(room, from: newcomer, at: "$m1", readAt: 1_700_000_500_000)
        await sheet.untilLooked(past: movedLooks)
        let said = (Self.plain(sheet.showing.stringValue), sheet.showing.isHidden, sheet.reloadButton.isHidden)
        let listAfter = (sheet.readers.map(\.reader.user), sheet.table.numberOfRows, sheet.total)
        await sheet.open()
        let reloaded = (sheet.total, sheet.readers.first?.reader.user, sheet.reloadButton.isHidden)
        window.close()
        await store.release()

        // Assert
        #expect(opened.0.count == 25 && opened.1 && opened.2 && opened.3, "\(opened)")
        #expect(afterMove.0 == 0 && afterMove.1 && afterMove.2, "\(afterMove)")
        #expect(said.0 == "1 more since you opened this" && !said.1 && !said.2, "\(said)")
        #expect(listAfter.0 == opened.0 && listAfter.1 == 25 && listAfter.2 == 25)
        #expect(reloaded.0 == 26 && reloaded.1 == newcomer && reloaded.2)
    }

    /// The sheet's name for VoiceOver follows its heading (row B38, 2026-11-19): opened from a menu that counted 25, it
    /// is "Seen by 25"; after a 26th reader and Reload the heading reads "Seen by 26" and so does the sheet's window, where
    /// before it kept "Seen by 25", the title it had when it was shown. The window is a plain one, as AppKit makes for a
    /// sheet presented from a view controller, named only through its accessibility setters.
    @Test func theSheetsNameFollowsItsHeadingAfterReload() async throws {
        // Arrange
        _ = NSApplication.shared
        let source = try Readers(count: 25)
        let sheet = SeenBySheetController(count: 25, times: MessageMenuReceiptsTests.listsTimes, today: .unknown, source: source.source)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 440, height: 520), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentViewController = sheet
        await sheet.open()
        let opened = (sheet.sheet?.titleLabel.stringValue, window.accessibilityTitle(), window.accessibilityLabel())

        // Act
        source.readers.insert(MessageReader(user: try UserId("@newcomer:example.org"), readAt: nil), at: 0)
        await sheet.open()
        let reloaded = (sheet.sheet?.titleLabel.stringValue, window.accessibilityTitle(), window.accessibilityLabel())
        window.close()

        // Assert
        let before = L10n.actionsMenuSeenBy(count: 25)
        let after = L10n.actionsMenuSeenBy(count: 26)
        #expect(opened.0 == before && opened.1 == before && opened.2 == before, "\(opened)")
        #expect(reloaded.0 == after && reloaded.1 == after && reloaded.2 == after, "\(reloaded)")
    }

    /// A read of the store that fails, when the sheet opens or on a later page, says "This list couldn't be read." with
    /// Try Again, keeps the count the menu gave in the title and the rows already read, and offers no Load More as if
    /// the list were whole; Try Again reads again.
    @Test func aFailedReadSaysSoAndTriesAgain() async throws {
        // Arrange
        let source = try Readers(count: 300)
        let sheet = SeenBySheetController(count: 300, times: MessageMenuReceiptsTests.listsTimes, today: .unknown, source: source.source)
        _ = sheet.view

        // Act
        source.failOrder = true
        await sheet.open()
        let openFailed = (sheet.sheet?.titleLabel.stringValue, Self.plain(sheet.showing.stringValue), sheet.tryAgainButton.isHidden, sheet.table.numberOfRows)
        source.failOrder = false
        await sheet.loadMore()
        let afterTryAgain = sheet.table.numberOfRows
        source.failNames = true
        await sheet.loadMore()
        let pageFailed = (Self.plain(sheet.showing.stringValue), sheet.tryAgainButton.isHidden, sheet.loadMoreButton.isHidden, sheet.table.numberOfRows)
        source.failNames = false
        await sheet.loadMore()
        let whole = (sheet.table.numberOfRows, sheet.tryAgainButton.isHidden)

        // Assert
        #expect(openFailed.0 == L10n.actionsMenuSeenBy(count: 300))
        #expect(openFailed.1 == L10n.seenByCouldNotRead() && !openFailed.2 && openFailed.3 == 0)
        #expect(afterTryAgain == 200)
        #expect(pageFailed.0 == L10n.seenByCouldNotRead() && !pageFailed.1 && pageFailed.2 && pageFailed.3 == 200)
        #expect(whole.0 == 300 && whole.1)
    }

    /// The sheet asks for the pictures of every row it holds, past the twentieth too, and a picture that arrives after it
    /// opened replaces that row's default avatar.
    @Test func picturesOfEveryRowAreAskedForAndTakenLate() async throws {
        // Arrange
        let source = try Readers(count: 30, withPictures: true)
        let sheet = SeenBySheetController(count: 30, times: MessageMenuReceiptsTests.listsTimes, today: .unknown, source: source.source)
        var wanted: Set<PersonPhoto> = []
        sheet.wantPhotos = { wanted = $0 }
        _ = sheet.view
        await sheet.open()
        let reader = try UserId("@r25:example.org")
        let before = sheet.rowFace(25)
        let picture = try #require(Self.picture())

        // Act
        let late = PersonPhoto(uri: try MxcUri("mxc://example.org/p25"), pixels: TimelinePeoplePhotos.rowPixels)
        sheet.showPhotos([late: picture])
        let after = sheet.rowFace(25)
        let row = try checkedRow(25, of: sheet.table.numberOfRows, "the Seen by sheet's table")
        let cell = sheet.table.view(atColumn: 0, row: row, makeIfNecessary: true) as? ReceiptReaderList.Cell
        let drawn = (cell?.portrait as? AvatarView)?.content

        // Assert
        #expect(wanted.count == 30 && wanted.contains(late))
        #expect(before == .defaultAvatar(userID: reader))
        #expect(after == .photo(picture) && drawn == .photo(picture))
    }

    /// A one-pixel picture, decoded from a PNG.
    static func picture() -> CGImage? {
        try? RoomListAvatarTests.image()
    }

    /// A Return key event for `window`.
    static func returnKey(in window: NSWindow) -> NSEvent? {
        NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "\r",
            charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)
    }

    /// `text` without bidirectional isolates.
    static func plain(_ text: String) -> String {
        String(text.unicodeScalars.filter { !(0x2066...0x2069).contains($0.value) }.map(Character.init))
    }
}

/// Readers a test scripts: their order now, which the test may change, and the names of any of them; either read can
/// be made to fail.
@MainActor
final class Readers {
    /// The order now.
    var readers: [MessageReader]
    /// Whether reading the order fails.
    var failOrder = false
    /// Whether naming fails.
    var failNames = false
    /// The position in the order of the first reader of each naming, in order.
    private(set) var named: [Int] = []
    /// Whether each reader has a picture.
    private let withPictures: Bool

    /// `count` readers, `@r0` newest.
    init(count: Int, withPictures: Bool = false) throws {
        readers = try (0..<count).map { MessageReader(user: try UserId("@r\($0):example.org"), readAt: nil) }
        self.withPictures = withPictures
    }

    /// The sheet's source over these readers.
    var source: SeenBySheetController.Source {
        SeenBySheetController.Source(
            order: { [unowned self] in self.failOrder ? nil : self.readers },
            names: { [unowned self] slice in
                guard !self.failNames else {
                    return nil
                }
                self.named.append(self.readers.firstIndex { $0.user == slice.first?.user } ?? -1)
                return slice.map { reader in
                    let index = reader.user.rawValue.dropFirst(2).prefix { $0.isNumber }
                    return NamedReader(
                        reader: reader, name: .named(UserText(String(reader.user.rawValue.dropFirst()))),
                        avatar: self.withPictures ? try? MxcUri("mxc://example.org/p\(index)") : nil)
                }
            })
    }
}
