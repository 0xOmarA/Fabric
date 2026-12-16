import AppKit
import FabricComponents
import FabricUI
import Testing

/// The right card beside the conversation, as Slack's thread pane: its width keeps Slack's share of the window until the
/// person drags it, its content starts after the divider column and under the conversation's header, which the
/// conversation card lends out while it reaches over the card and takes back after.
@MainActor
struct RightCardHangTests {
    /// The docked card takes Slack's split share above the breakpoint and half of what the sidebar leaves at or below it,
    /// less the gap before it.
    @Test func dockedCardWidthFollowsSlacksSplitView() {
        let widths = [1564, 1302, 1202, 1200, 1125, 1100].map { MainSplitViewController.dockedCardWidth(forWindowWidth: CGFloat($0)) }

        #expect(widths == [443, 364, 334, 424, 395, 386])
    }

    /// The content starts after the leading inset and under the top one, runs on under the trailing rim, and mirrors
    /// right to left; an unflipped card keeps the content's foot at its own.
    @Test func contentInsetFramesTheContentInTheCard() {
        let bounds = CGRect(x: 0, y: 0, width: 400, height: 600)
        let inset = CardContentInset(leading: 1, top: 87, underTrailingRim: 2)

        let flipped = inset.frame(in: bounds, rightToLeft: false, flipped: true)
        let unflipped = inset.frame(in: bounds, rightToLeft: false, flipped: false)
        let mirrored = inset.frame(in: bounds, rightToLeft: true, flipped: true)

        #expect(flipped == CGRect(x: 1, y: 87, width: 401, height: 513))
        #expect(unflipped == CGRect(x: 1, y: 0, width: 401, height: 513))
        #expect(mirrored == CGRect(x: -2, y: 87, width: 401, height: 513))
    }

    /// A lent header moves to the host and the card stops framing it, though it keeps the header's height; taken back,
    /// it is in the card again under the pane.
    @Test func conversationCardLendsItsHeaderAndTakesItBack() {
        let card = ConversationCardController(pane: NSViewController.empty())
        card.view.frame = CGRect(x: 0, y: 0, width: 600, height: 500)
        let header = NSViewController.empty()
        card.slots.fill(.header, with: header)
        card.showsHeader = true
        let host = NSView(frame: CGRect(x: 0, y: 0, width: 1000, height: 500))
        var changes = 0
        card.headerShownChanged = { changes += 1 }

        card.lendHeader(to: host)
        header.view.frame = CGRect(x: 0, y: 0, width: 1000, height: 87)
        card.view.layoutSubtreeIfNeeded()
        let lent = (inHost: host.subviews.contains(header.view), width: header.view.frame.width, paneTop: card.pane.view.frame.minY)
        card.lendHeader(to: nil)
        card.view.layoutSubtreeIfNeeded()
        card.showsHeader = false

        #expect(lent.inHost)
        #expect(lent.width == 1000)
        #expect(lent.paneTop == ConversationHeaderView.height)
        #expect(!card.headerLent)
        #expect(card.view.subviews.contains(header.view))
        #expect(header.view.frame.width == 600)
        #expect(changes == 1)
    }
}

private extension NSViewController {
    /// A controller over a plain view.
    static func empty() -> NSViewController {
        let controller = NSViewController()
        controller.view = NSView()
        return controller
    }
}
