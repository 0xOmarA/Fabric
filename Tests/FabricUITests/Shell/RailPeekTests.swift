import AppKit
import FabricTestScratchTesting
import FabricComponents
import FabricCore
import FabricUI
import Testing

/// Slack's peek card beside a rail tab (`RailPeek`): resting on a tab shows its list in a card after the delay, the
/// pointer on the card keeps it, and leaving both closes it. The delays are the injected `schedule`.
@MainActor
@Suite(.serialized)
struct RailPeekTests {
    /// A peek whose delays wait until `passDelays`, over a window holding a tab's item.
    @MainActor
    final class Scene {
        let peek = RailPeek()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1_000, height: 978), styleMask: [.titled], backing: .buffered, defer: true)
        let item = NSView(frame: NSRect(x: 0, y: 700, width: 67, height: 52))
        var waits: [@MainActor () -> Void] = []
        var asked: [RailTab] = []
        /// What resting on the account shows.
        var switcher: NSViewController?

        init() {
            window.isReleasedWhenClosed = false
            window.contentView?.addSubview(item)
            peek.schedule = { [unowned self] _, action in self.waits.append(action) }
            peek.content = { [unowned self] target in
                guard case .tab(let tab) = target else { return self.switcher }
                self.asked.append(tab)
                let controller = NSViewController()
                controller.view = NSView()
                return controller
            }
        }

        /// Every delay asked for so far passes.
        func passDelays() {
            let due = waits
            waits = []
            for action in due { action() }
        }

        func close() {
            peek.close()
            window.close()
        }
    }

    /// Resting on a tab shows its card only once the delay passed, at Slack's place and width; leaving closes it.
    @Test func aRestedTabPeeksAfterTheDelayAndLeavingCloses() throws {
        // Arrange
        let scene = Scene()
        defer { scene.close() }

        // Act
        scene.peek.rest(on: .directMessages, item: scene.item)
        let early = scene.peek.isShown
        scene.passDelays()
        let shown = scene.peek.isShown
        let body = try #require(scene.peek.popover?.content.view.frame)
        scene.peek.leave(.directMessages)
        scene.passDelays()

        // Assert
        #expect(!early)
        #expect(shown && scene.asked == [.directMessages])
        #expect(body.size == CGSize(width: 360, height: 636))
        #expect(!scene.peek.isShown)
    }

    /// The pointer reaching the card within the grace keeps it; leaving the card closes it.
    @Test func thePointerOnTheCardKeepsIt() {
        // Arrange
        let scene = Scene()
        defer { scene.close() }
        scene.peek.rest(on: .home, item: scene.item)
        scene.passDelays()

        // Act
        scene.peek.leave(.home)
        scene.peek.pointerOnCard(true)
        scene.passDelays()
        let kept = scene.peek.isShown
        scene.peek.pointerOnCard(false)
        scene.passDelays()

        // Assert
        #expect(kept)
        #expect(!scene.peek.isShown)
    }

    /// Leaving the tab before the delay shows nothing.
    @Test func leavingFirstShowsNothing() {
        // Arrange
        let scene = Scene()
        defer { scene.close() }

        // Act
        scene.peek.rest(on: .directMessages, item: scene.item)
        scene.peek.leave(.directMessages)
        scene.passDelays()
        scene.passDelays()

        // Assert
        #expect(!scene.peek.isShown)
        #expect(scene.asked.isEmpty)
    }

    /// The card stands right of the rail at Slack's top, as tall as Slack's where the window allows and shorter in a
    /// shorter window.
    @Test func theCardTakesSlacksPlaceAndShortensInAShortWindow() {
        // Act
        let tall = RailPeek.frame(in: CGRect(x: 0, y: 0, width: 1_399, height: 978))
        let short = RailPeek.frame(in: CGRect(x: 0, y: 0, width: 1_399, height: 800))

        // Assert
        #expect(tall == CGRect(x: 67, y: 978 - 193 - 636, width: 360, height: 636))
        #expect(short == CGRect(x: 67, y: 16, width: 360, height: 800 - 193 - 16))
    }

    @Test func homePreviewAlignsWithTheHomeItemEvenInAShortWindow() {
        let tall = RailPeek.frame(in: CGRect(x: 0, y: 0, width: 1_399, height: 978), homeItemTop: 866)
        let short = RailPeek.frame(in: CGRect(x: 0, y: 0, width: 1_399, height: 480), homeItemTop: 368)

        #expect(tall.maxY == 866 && tall.height == 636)
        #expect(short.maxY == 368 && short.minY == 16)
    }

    /// Resting on the account tile shows Slack's workspace switcher once the delay passed: 360 pt wide, 4 pt from the
    /// window's edge and 9.5 pt under the tile, as tall as its rows; leaving closes it.
    @Test func theAccountRestShowsTheSwitcherUnderTheTile() throws {
        // Arrange
        let scene = Scene()
        defer { scene.close() }
        let tile = NSView(frame: NSRect(x: 17, y: 978 - 84, width: 36, height: 36))
        scene.window.contentView?.addSubview(tile)
        scene.switcher = AccountSwitcherCard(entries: [Self.entry("Me", shown: true) {}], addTitle: "Add account…") {}

        // Act
        scene.peek.rest(on: .account, item: tile)
        scene.passDelays()
        let shown = scene.peek.target
        let body = try #require(scene.peek.popover?.content.view.frame)
        scene.peek.leave(.account)
        scene.passDelays()

        // Assert
        #expect(shown == .account && scene.asked.isEmpty)
        #expect(body.size == CGSize(width: 360, height: 112))
        #expect(RailPeek.accountFrame(under: tile.frame, height: 112) == CGRect(x: 4, y: 978 - 93.5 - 112, width: 360, height: 112))
        #expect(!scene.peek.isShown)
    }

    /// The switcher lists each account with its keys, then Add account…; a row's click closes the card first, then runs
    /// the row's action: the account's switch, or Add account.
    @Test func theSwitcherRowsRunTheirActions() throws {
        // Arrange
        var ran: [String] = []
        let card = AccountSwitcherCard(
            entries: [Self.entry("Me", keys: "⌘1", shown: true) { ran.append("Me") }, Self.entry("Work", keys: "⌘2", shown: false) { ran.append("Work") }],
            addTitle: "Add account…"
        ) { ran.append("add") }
        card.chosen = { ran.append("closed") }
        _ = card.view

        // Act
        let work = try checked(1, of: card.rows, "Work account")
        let add = try checked(2, of: card.rows, "Add account")
        work.press()
        add.press()

        // Assert
        #expect(card.rows.map(\.title) == ["Me", "Work", "Add account…"])
        #expect(card.rows.map(\.keys) == ["⌘1", "⌘2", nil])
        #expect(ran == ["closed", "Work", "closed", "add"])
        #expect(card.preferredContentSize == CGSize(width: 360, height: 4 + 52 * 3 + 4))
    }

    /// An account entry named `name`.
    static func entry(_ name: String, keys: String? = nil, shown: Bool, choose: @escaping @MainActor () -> Void) -> AccountSwitcherEntry {
        AccountSwitcherEntry(tile: NSImage(size: CGSize(width: 36, height: 36)), name: name, server: "example.org", keys: keys, isShown: shown, choose: choose)
    }
}

/// The DMs list's header in a peek card: Slack's 44 pt header with its smaller title and the Unreads switch, no New
/// Message; Home's header in a peek stays the sidebar's own.
@MainActor
@Suite
struct RailPeekHeaderTests {
    /// Over DMs the peek header is short and offers no New Message; over Home it keeps the sidebar's header.
    @Test func theDMsPeekHeaderIsSlacksAndHomesStaysTheSidebars() {
        // Arrange
        let dms = ListHeaderView(frame: NSRect(x: 0, y: 0, width: 360, height: 50))
        dms.show(ListHeaderContent(title: "Direct messages", topic: nil, filter: nil, kind: .directMessages))
        let home = ListHeaderView(frame: NSRect(x: 0, y: 0, width: 360, height: 50))
        home.show(ListHeaderContent(title: "example.org", topic: nil, filter: nil))
        let sidebarHeight = home.height

        // Act
        dms.isPeek = true
        home.isPeek = true

        // Assert
        #expect(dms.height == 44)
        #expect(dms.newMessage.isHidden && dms.unreadSwitchShown)
        #expect(!home.peeks && home.height == sidebarHeight && !home.newMessage.isHidden)
    }
}
