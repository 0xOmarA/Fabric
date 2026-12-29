import AppKit
import FabricComponents
import FabricUI
import Testing

/// The right card keeps its chosen width and insets only the space it shares with its neighbours.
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
}
