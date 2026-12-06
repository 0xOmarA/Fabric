import AppKit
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

        init() {
            window.isReleasedWhenClosed = false
            window.contentView?.addSubview(item)
            peek.schedule = { [unowned self] _, action in self.waits.append(action) }
            peek.content = { [unowned self] tab in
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
