import AppKit
import FabricComponents
import FabricUI
import Testing

/// The rail's space region fades its clipped edges over the half gap between tiles, 6 pt (DESIGN.md 3.3.4): the bottom
/// while tiles lie below the visible part, the top once tiles are scrolled past it, neither when every tile fits. The
/// fades lie over the region's first and last 6 pt, across the 72 pt rail, and take no clicks.
@MainActor
struct RailFadeTests {
    /// A rail 860 pt tall (the window's 900 minus the band), hosting a region whose document is `documentHeight` tall.
    static func rail(documentHeight: CGFloat) -> (RailView, NSScrollView) {
        let rail = RailView()
        rail.frame = CGRect(x: 0, y: 0, width: 72, height: 860)
        let region = NSScrollView()
        region.hasVerticalScroller = false
        region.documentView = FlippedClearView(frame: CGRect(x: 0, y: 0, width: 72, height: documentHeight))
        rail.hasSpaces = true
        rail.showSpaces(region)
        rail.layoutSubtreeIfNeeded()
        rail.spaceRegion.layoutSubtreeIfNeeded()
        return (rail, region)
    }

    /// Overflowing tiles show the bottom fade at rest, both fades scrolled to the middle and the top fade alone at the
    /// end; a region whose tiles fit shows neither.
    @Test func railFadesItsClippedSpaceEdges() {
        // Arrange
        let (rail, region) = Self.rail(documentHeight: 1_500)
        let (fitting, _) = Self.rail(documentHeight: 100)

        // Act
        let atRest = (top: rail.topFade.isHidden, bottom: rail.bottomFade.isHidden)
        let regionFrame = region.frame
        let bottomFrame = rail.bottomFade.frame
        let topFrame = rail.topFade.frame
        region.contentView.scroll(to: NSPoint(x: 0, y: 200))
        let middle = (top: rail.topFade.isHidden, bottom: rail.bottomFade.isHidden)
        let end = 1_500 - region.contentView.bounds.height
        region.contentView.scroll(to: NSPoint(x: 0, y: end))
        let atEnd = (top: rail.topFade.isHidden, bottom: rail.bottomFade.isHidden)

        // Assert
        #expect(atRest == (top: true, bottom: false))
        #expect(middle == (top: false, bottom: false))
        #expect(atEnd == (top: false, bottom: true))
        #expect(fitting.topFade.isHidden && fitting.bottomFade.isHidden)
        #expect(rail.showsSpaces)
        #expect(bottomFrame == CGRect(x: 0, y: regionFrame.maxY - 6, width: 72, height: 6))
        #expect(topFrame == CGRect(x: 0, y: regionFrame.minY, width: 72, height: 6))
        #expect(rail.bottomFade.hitTest(NSPoint(x: 36, y: bottomFrame.midY)) == nil)
    }
}

/// One column (the owner's word of 2026-11-13, DESIGN.md 3.3.4, C31): the account's spaces are tiles in the rail under
/// Mentions, after a 24 pt hairline, scrolling under the fixed tabs; no view lies left of the rail, with or without
/// spaces, in either direction of writing.
@MainActor
struct SingleRailColumnTests {
    /// A shell in a 1440 x 900 window, its rail hosting a region whose document is `documentHeight` tall.
    static func shell(documentHeight: CGFloat, rightToLeft: Bool = false) -> (ShellRootController, NSWindow, NSScrollView) {
        let shell = ShellRootController(list: NSViewController(), conversation: NSViewController(), right: NSViewController(), options: .shared)
        for controller in [shell.listPane.content, shell.conversationCard.content, shell.rightCard.content] {
            controller.view = NSView()
        }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1440, height: 900), styleMask: [.titled, .resizable], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentViewController = shell
        window.setContentSize(NSSize(width: 1440, height: 900))
        if rightToLeft {
            shell.field.userInterfaceLayoutDirection = .rightToLeft
        }
        let region = NSScrollView()
        region.hasVerticalScroller = false
        region.documentView = FlippedClearView(frame: CGRect(x: 0, y: 0, width: 72, height: documentHeight))
        return (shell, window, region)
    }

    /// With spaces the rail stays at the window's leading edge and the split view right after it, as without; the
    /// space region is inside the rail, under Mentions' label and the hairline, and above the + circle; nothing in the
    /// field lies left of the rail.
    @Test func spacesFollowMentionsInTheRailAndNothingLiesLeftOfIt() {
        // Arrange
        let (shell, window, region) = Self.shell(documentHeight: 200)
        shell.view.layoutSubtreeIfNeeded()
        let without = (shell.rail.frame, shell.split.view.frame.minX)

        // Act
        shell.rail.showSpaces(region)
        shell.rail.hasSpaces = true
        shell.view.layoutSubtreeIfNeeded()
        shell.rail.layoutSubtreeIfNeeded()
        let rail = shell.rail
        let mentions = rail.mentionsTile?.frame ?? .zero
        let hairline = rail.spaceHairline.frame
        let spaces = rail.spaceRegion.frame
        let leftOfRail = shell.field.subviews.filter { !$0.isHidden && $0.frame.maxX <= rail.frame.minX && $0.frame.width > 0 && $0 !== rail }
        let with = (rail.frame, shell.split.view.frame.minX)
        let leading = shell.conversationCard.card.convert(shell.conversationCard.card.bounds, to: nil).minX
        window.close()

        // Assert
        let width = FabricMetric[.railWidth]
        #expect(without.0 == CGRect(x: 0, y: 40, width: width, height: 860) && without.1 == width)
        #expect(with.0 == without.0 && with.1 == width)
        #expect(rail.spaceRegion.isDescendant(of: rail) && !rail.spaceRegion.isHidden && !rail.spaceHairline.isHidden)
        #expect(hairline.width == 24 && hairline.height == 1 && hairline.minY > mentions.maxY && abs(hairline.midX - width / 2) < 0.5)
        #expect(spaces.minY >= hairline.maxY && spaces.maxY <= rail.createTile.frame.minY && spaces.width == width)
        #expect(leftOfRail.isEmpty, "\(leftOfRail.map { "\(type(of: $0)) \($0.frame)" })")
        #expect(abs(leading - (width + shell.listPane.view.frame.width)) < 0.5)
    }

    /// Scrolling the space region moves its tiles and never the tabs, their labels or the hairline above it.
    @Test func scrollingTheSpacesNeverMovesTheTabs() {
        // Arrange
        let (shell, window, region) = Self.shell(documentHeight: 1_500)
        shell.rail.showSpaces(region)
        shell.rail.hasSpaces = true
        shell.view.layoutSubtreeIfNeeded()
        shell.rail.layoutSubtreeIfNeeded()
        let rail = shell.rail
        let before = (rail.tabTiles.map(\.frame), rail.spaceHairline.frame, rail.spaceRegion.frame)
        let document = region.documentView?.convert(region.documentView?.bounds ?? .zero, to: rail).minY

        // Act
        region.contentView.scroll(to: NSPoint(x: 0, y: 300))
        region.reflectScrolledClipView(region.contentView)
        rail.layoutSubtreeIfNeeded()
        let after = (rail.tabTiles.map(\.frame), rail.spaceHairline.frame, rail.spaceRegion.frame)
        let scrolled = region.documentView?.convert(region.documentView?.bounds ?? .zero, to: rail).minY
        window.close()

        // Assert
        #expect(after.0 == before.0)
        #expect(after.1 == before.1)
        #expect(after.2 == before.2)
        #expect((document ?? 0) - (scrolled ?? 0) == 300)
    }

    /// In a right-to-left language the rail mirrors with the shell (3.3.3): at 1440 pt it runs along the window's right
    /// edge, with its spaces inside it, and the split view fills the rest from x 0.
    @Test func singleRailMirrorsRightToLeft() {
        // Arrange
        let (shell, window, region) = Self.shell(documentHeight: 200, rightToLeft: true)

        // Act
        shell.rail.showSpaces(region)
        shell.rail.hasSpaces = true
        shell.view.needsLayout = true
        shell.view.layoutSubtreeIfNeeded()
        let rail = shell.rail.frame
        let split = shell.split.view.frame
        let inside = shell.rail.spaceRegion.isDescendant(of: shell.rail)
        window.close()

        // Assert
        let width = FabricMetric[.railWidth]
        #expect(rail == CGRect(x: 1440 - width, y: 40, width: width, height: 860))
        #expect(split.minX == 0 && split.width == 1440 - width)
        #expect(inside)
    }
}
