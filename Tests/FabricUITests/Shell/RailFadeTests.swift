import AppKit
import FabricUI
import Testing

/// The space column's region fades its clipped edges over the half gap between tiles, 8 pt (DESIGN.md 3.3.4): the
/// bottom while tiles lie below the visible part, the top once tiles are scrolled past it, neither when every tile fits.
/// The fades lie over the region's first and last 8 pt, across the 64 pt column, and take no clicks.
@MainActor
struct RailFadeTests {
    /// A rail whose space column is 860 pt tall (the window's 900 minus the band), hosting a region whose document is
    /// `documentHeight` tall.
    static func rail(documentHeight: CGFloat) -> (RailView, NSScrollView) {
        let rail = RailView()
        rail.frame = CGRect(x: 64, y: 0, width: 72, height: 860)
        rail.spaceColumn.frame = CGRect(x: 0, y: 0, width: 64, height: 860)
        let region = NSScrollView()
        region.hasVerticalScroller = false
        region.documentView = FlippedClearView(frame: CGRect(x: 0, y: 0, width: 64, height: documentHeight))
        rail.hasSpaces = true
        rail.showSpaces(region)
        rail.spaceColumn.layoutSubtreeIfNeeded()
        return (rail, region)
    }

    /// Overflowing tiles show the bottom fade at rest, both fades scrolled to the middle and the top fade alone at the
    /// end; a region whose tiles fit shows neither.
    @Test func railFadesItsClippedSpaceEdges() {
        // Arrange
        let (rail, region) = Self.rail(documentHeight: 1_500)
        let (fitting, _) = Self.rail(documentHeight: 200)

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
        #expect(rail.showsSpaceColumn)
        #expect(bottomFrame == CGRect(x: 0, y: regionFrame.maxY - 8, width: 64, height: 8))
        #expect(topFrame == CGRect(x: 0, y: regionFrame.minY, width: 64, height: 8))
        #expect(rail.bottomFade.hitTest(NSPoint(x: 32, y: bottomFrame.midY)) == nil)
    }
}

/// The account's spaces are Slack's workspace switcher (DESIGN.md 3.3.4, C31; shell/020): their own 64 pt column on the
/// field left of the rail, from the band down, with the rail and the list pane moved right by it; an account with no
/// spaces has no column and the rail starts at the window's leading edge.
@MainActor
struct SpaceColumnTests {
    /// With spaces the field holds the column at x 0, the rail at x 64 and the split view at x 136; the conversation
    /// starts after both; once the spaces go, the column leaves the field and the rail is back at x 0.
    @Test func spacesTakeTheirOwnColumnLeftOfTheRail() {
        // Arrange
        let shell = ShellRootController(list: NSViewController(), conversation: NSViewController(), right: NSViewController(), options: .shared)
        for controller in [shell.listPane.content, shell.conversationCard.content, shell.rightCard.content] {
            controller.view = NSView()
        }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1440, height: 900), styleMask: [.titled, .resizable], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentViewController = shell
        window.setContentSize(NSSize(width: 1440, height: 900))
        let region = NSScrollView()
        region.documentView = FlippedClearView(frame: CGRect(x: 0, y: 0, width: 64, height: 200))

        // Act
        shell.view.layoutSubtreeIfNeeded()
        let inField = { shell.field.subviews.contains { $0 === shell.rail.spaceColumn } }
        let before = (shell.rail.frame.minX, !inField())
        shell.rail.showSpaces(region)
        shell.rail.hasSpaces = true
        shell.view.layoutSubtreeIfNeeded()
        let column = shell.rail.spaceColumn.frame
        let shown = (shell.rail.frame, shell.split.view.frame.minX, inField(), region.frame.width)
        let leading = shell.conversationLeading
        shell.rail.hasSpaces = false
        shell.view.layoutSubtreeIfNeeded()
        let after = (shell.rail.frame.minX, !inField(), shell.split.view.frame.minX)
        window.close()

        // Assert
        #expect(before == (0, true))
        #expect(column == CGRect(x: 0, y: 40, width: 64, height: 860))
        #expect(shown.0 == CGRect(x: 64, y: 40, width: 72, height: 860))
        #expect(shown.1 == 136 && shown.2 && shown.3 == 64)
        #expect(abs(leading - (136 + shell.listPane.view.frame.width)) < 0.5)
        #expect(after == (0, true, 72))
    }

    /// In a right-to-left language the column and the rail mirror with the shell (3.3.3): at 1440 pt the column runs
    /// along the window's right edge from x 1376, the rail inside it from x 1304, and the split view fills the rest from
    /// x 0; the conversation's leading edge, measured from the right edge, counts both.
    @Test func spaceColumnMirrorsRightToLeft() {
        // Arrange
        let shell = ShellRootController(list: NSViewController(), conversation: NSViewController(), right: NSViewController(), options: .shared)
        for controller in [shell.listPane.content, shell.conversationCard.content, shell.rightCard.content] {
            controller.view = NSView()
        }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1440, height: 900), styleMask: [.titled, .resizable], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentViewController = shell
        window.setContentSize(NSSize(width: 1440, height: 900))
        shell.field.userInterfaceLayoutDirection = .rightToLeft
        let region = NSScrollView()
        region.documentView = FlippedClearView(frame: CGRect(x: 0, y: 0, width: 64, height: 200))

        // Act
        shell.rail.showSpaces(region)
        shell.rail.hasSpaces = true
        shell.view.needsLayout = true
        shell.view.layoutSubtreeIfNeeded()
        let column = shell.rail.spaceColumn.frame
        let rail = shell.rail.frame
        let split = shell.split.view.frame
        let leading = shell.conversationLeading
        shell.rail.hasSpaces = false
        shell.view.layoutSubtreeIfNeeded()
        let after = (shell.rail.frame.minX, shell.split.view.frame)
        window.close()

        // Assert
        #expect(column == CGRect(x: 1376, y: 40, width: 64, height: 860))
        #expect(rail == CGRect(x: 1304, y: 40, width: 72, height: 860))
        #expect(split.minX == 0 && split.width == 1304)
        #expect(abs(leading - (136 + shell.listPane.view.frame.width)) < 0.5)
        #expect(after.0 == 1368 && after.1.minX == 0 && after.1.width == 1368)
    }
}
