import AppKit
import FabricComponents
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricStore
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// The main window's shell as the production composition builds it (DESIGN.md 3.3, C30, C31, CR-W14-1): the compact
/// chrome, the field holding the rail and the split view, the three split items, the toolbar's band, Slack's joined
/// container and the edge-to-edge switch, the list pane's snap, the right card's collapse rule and the card's slots.
/// Windows stay off screen; geometry is read back from the laid-out views.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct WindowShellTests {
    /// A launch with no conversation saved as last open on this Mac opens none, and neither does Home chosen after it (the
    /// lead's decision of 2026-11-23: Slack shows the conversation you last had open, never one picked by activity, and
    /// the app never opens a conversation the person did not choose). Every unread conversation keeps its count and no
    /// read receipt or read marker leaves. Fails if the launch or the first Home visit opens a conversation by itself,
    /// as the newest-activity choice did: that clears the conversation's unread while the server still counts it and
    /// can tell others it was read.
    @Test func aLaunchWithUnreadConversationsOpensNoneAndSendsNoReceipt() async throws {
        // Arrange
        let older = try RoomId("!room0:fabric.test")
        let newest = try RoomId("!room1:fabric.test")
        let unread = [
            SceneMessage.text("$older-unread:fabric.test", in: older, body: "Are you there?", at: 1_700_000_200_000),
            SceneMessage.text("$newest-unread:fabric.test", in: newest, body: "A newer conversation", at: 1_700_000_300_000),
        ]

        // Act
        let open = try await OpenWindow.launch(rooms: 2, messages: 1, extra: unread)
        await open.scene.settle {
            let items = open.session.listModel.content.items
            return items.count == 2 && items.allSatisfy { $0.badge != .notCounted }
        }
        await open.commandsSettled()
        open.window.perform(.home)
        await open.commandsSettled()
        _ = await open.scene.rest()
        let shown = open.session.shownRoom
        let badges = Dictionary(uniqueKeysWithValues: open.session.listModel.content.items.map { ($0.id, $0.badge) })
        let receipts = open.scene.transport.paths.filter { $0.contains("/receipt/") || $0.contains("/read_markers") }
        await open.close()

        // Assert
        #expect(shown == nil)
        #expect(badges[older].map { $0 != .none && $0 != .notCounted } == true, "\(badges)")
        #expect(badges[newest].map { $0 != .none && $0 != .notCounted } == true, "\(badges)")
        #expect(receipts.isEmpty, "\(receipts)")
    }

    /// The window has 3.3.1's chrome: full-size content through the titlebar and a hidden title, the compact
    /// unified toolbar with no separator, the 470 x 480 minimum (the rail, which holds the spaces, and the conversation card), and "Fabric" as the title with no conversation shown.
    @Test func mainWindowChromeIsCompact() throws {
        // Arrange
        let scene = try AppScene()
        let controller = MainWindowController(parts: scene.parts)
        let window = try #require(controller.window)

        // Act
        controller.present()

        // Assert
        #expect(window.styleMask.contains(.fullSizeContentView))
        #expect(!window.titlebarAppearsTransparent)
        #expect(window.titleVisibility == .hidden)
        #expect(window.toolbarStyle == .unifiedCompact)
        #expect(window.titlebarSeparatorStyle == .none)
        #expect(window.contentMinSize == NSSize(width: 470, height: 480))
        #expect(window.title == "Fabric")
    }

    /// The toolbar holds the band (Back, Forward, the search field and Help, as Slack's title bar) and nothing else,
    /// with a call or without (Slack's title bar carries nothing for a huddle); nothing is centred, it cannot be
    /// customised and shows icons only, and nothing in the band is glass.
    @Test func toolbarItemsAreInOrder() throws {
        // Arrange
        let scene = try AppScene()
        let controller = MainWindowController(parts: scene.parts)
        let toolbar = try #require(controller.window?.toolbar)

        // Act
        controller.present()
        let identifiers = toolbar.items.map(\.itemIdentifier)

        // Assert
        #expect(identifiers == [MainToolbar.bandItem])
        #expect(toolbar.centeredItemIdentifiers.isEmpty)
        let band = controller.toolbar.band
        #expect(band.subviews.map(ObjectIdentifier.init) == [band.back, band.forward, band.searchField, band.help].map(ObjectIdentifier.init))
        #expect(band.subviews.allSatisfy { !($0 is NSGlassEffectView) })
        #expect(toolbar.allowsUserCustomization == false)
        #expect(toolbar.displayMode == .iconOnly)
        #expect(MainToolbar.identifiers(for: .shown) == [MainToolbar.bandItem])
        #expect(MainToolbar.identifiers(for: .hidden).isEmpty)
    }

    @Test func fullScreenPlacesTheLiveToolbarOverTheFieldAndRestoresItOnExit() throws {
        // Arrange
        let scene = try AppScene()
        let controller = MainWindowController(parts: scene.parts)
        let window = try #require(controller.window)
        let toolbar = controller.toolbar
        let field = controller.shell.field
        controller.present()
        window.layoutIfNeeded()
        try #require(window.toolbar === toolbar.toolbar)

        // Act
        NotificationCenter.default.post(name: NSWindow.didEnterFullScreenNotification, object: window)
        window.setContentSize(NSSize(width: 1500, height: 900))
        window.layoutIfNeeded()

        // Assert
        #expect(controller.shell.isFullScreen)
        #expect(window.toolbar == nil)
        #expect(toolbar.band.isDescendant(of: field))
        #expect(toolbar.band.accessibilityRole() == .toolbar)
        #expect(toolbar.band.frame.width == field.bounds.width)
        #expect(toolbar.band.frame.maxY <= controller.shell.rail.frame.minY)
        if let folder = ProcessInfo.processInfo.environment["FABRIC_COMPONENT_GALLERY_DIR"] {
            let bitmap = try GalleryRenderer.bitmap(of: field)
            let png = try #require(bitmap.representation(using: .png, properties: [:]))
            try png.write(to: URL(fileURLWithPath: folder).appendingPathComponent("full-screen-toolbar.png"))
        }
        toolbar.band.help.performClick(nil)
        #expect(controller.statistics.helpOpened == 1)
        toolbar.apply(.hidden)
        #expect(toolbar.band.isHidden)
        toolbar.apply(.shown)
        #expect(!toolbar.band.isHidden)

        NotificationCenter.default.post(name: NSWindow.didExitFullScreenNotification, object: window)
        window.layoutIfNeeded()
        #expect(!controller.shell.isFullScreen)
        #expect(window.toolbar === toolbar.toolbar)
        #expect(toolbar.item(MainToolbar.bandItem)?.view === toolbar.band)
        #expect(!toolbar.band.isDescendant(of: field))
    }

    /// The root field holds the rail, split view and keyboard resize handle. The split's items are the list pane
    /// (a plain item, never the system's sidebar, Slack's share of the window by default, 181 to 451), the conversation card (at least 400 pt)
    /// and the right card (collapsed; at least 320 pt plus the trailing gutter), every one
    /// without a titlebar separator, and the divider takes no width. The right card's numbers: DESIGN.md 2.10,
    /// `rightCardWidth` gives the 400 pt default and 320 pt minimum for the card itself (the thread and the profile in its
    /// slot); 3.3.1, "the container stops `cardGutter` (4 pt) of field before the window's trailing and bottom edges".
    /// The card insets itself by that gutter inside its item, so the item's minimum is 324 pt while the cards
    /// float, 320 edge to edge. Nothing of the system's sidebar glass is in the window: no Liquid Glass holds the
    /// list pane, as Slack's list pane is its own panel (2.9.3).
    @Test func splitItemsAreListConversationRightCard() throws {
        // Arrange
        let scene = try AppScene()
        let controller = MainWindowController(parts: scene.parts)
        let window = try #require(controller.window)

        // Act
        controller.present()
        window.layoutIfNeeded()
        let split = controller.split
        let field = try #require(window.contentView as? FieldView)

        // Assert
        let shellViews: [NSView] = [controller.shell.rail, split.view, controller.shell.sidebarDivider]
        #expect(field.subviews.map(ObjectIdentifier.init) == shellViews.map(ObjectIdentifier.init))
        #expect(split.splitViewItems.map(\.behavior) == [.default, .default, .default])
        #expect(split.listItem.canCollapse && split.listItem.canCollapseFromWindowResize)
        let listPane = split.listItem.viewController.view
        let glassAround = Self.views(in: split.splitView).contains { $0 is NSGlassEffectView && listPane.isDescendant(of: $0) }
        #expect(!glassAround)
        #expect(split.listItem.minimumThickness == 181)
        #expect(split.listItem.maximumThickness == 451)
        #expect(split.conversationItem.minimumThickness == 400)
        let gutter: CGFloat = controller.shell.layout == .edgeToEdge ? 0 : 4
        #expect(split.rightCardItem.minimumThickness == 320 + gutter)
        #expect(split.rightCardItem.maximumThickness == NSSplitViewItem.unspecifiedDimension)
        #expect(split.conversationItem.holdingPriority > split.rightCardItem.holdingPriority)
        #expect(split.rightCardItem.isCollapsed)
        #expect(split.splitView.dividerThickness == 0)
        #expect(split.splitViewItems.allSatisfy { $0.titlebarSeparatorStyle == .none })
        #expect(abs(split.listItem.viewController.view.frame.width - MainSplitViewController.listWidth(forWindowWidth: window.frame.width)) < 1)
    }

    /// At 1440 x 900 the shell is Slack's container: the rail is 70 pt wide from the band down, the split view starts
    /// at x 70 and stops 4 pt above the bottom, and the conversation card meets the list pane and stops 4 pt before the
    /// trailing edge; with the right card open the two cards meet, and the right card stops 4 pt before the edge. Only
    /// the container's outer corners are round, each Slack's 6 pt, the bottom trailing one included.
    @Test func cardsJoinTheListPaneInSlacksContainer() throws {
        // Arrange
        let scene = try AppScene()
        let controller = MainWindowController(parts: scene.parts)
        let window = try #require(controller.window)
        controller.present()
        window.setContentSize(NSSize(width: 1440, height: 900))
        window.layoutIfNeeded()

        // Act
        let rail = controller.shell.rail.frame
        let splitFrame = controller.split.view.frame
        let list = controller.split.listItem.viewController.view.convert(controller.split.listItem.viewController.view.bounds, to: nil)
        let closedCard = controller.shell.conversationCard.card.convert(controller.shell.conversationCard.card.bounds, to: nil)
        let closedRadii = controller.shell.conversationCard.card.appliedRadii
        controller.split.showRightCard(true)
        window.layoutIfNeeded()
        let openCard = controller.shell.conversationCard.card.convert(controller.shell.conversationCard.card.bounds, to: nil)
        let rightCard = controller.shell.rightCard.card.convert(controller.shell.rightCard.card.bounds, to: nil)
        let openRadii = controller.shell.conversationCard.card.appliedRadii
        let rightRadii = controller.shell.rightCard.card.appliedRadii

        // Assert
        #expect(rail == CGRect(x: 0, y: 40, width: 70, height: 860))
        #expect(splitFrame == CGRect(x: 70, y: 40, width: 1370, height: 856))
        #expect(abs(closedCard.minX - list.maxX) < 0.5)
        #expect(abs(1440 - closedCard.maxX - 4) < 0.5)
        #expect(abs(closedCard.minY - 4) < 0.5)
        #expect(abs(rightCard.minX - openCard.maxX) < 0.5, "\(openCard) \(rightCard)")
        #expect(abs(1440 - rightCard.maxX - 4) < 0.5)
        #expect(controller.shell.layout == .floating)
        #expect(closedRadii == CornerRadii(topLeading: 0, topTrailing: 6, bottomLeading: 0, bottomTrailing: 6))
        #expect(openRadii == CornerRadii(uniform: 0))
        #expect(rightRadii == CornerRadii(topLeading: 0, topTrailing: 6, bottomLeading: 0, bottomTrailing: 6))
        #expect(controller.shell.listPane.corners == .floating)
    }

    /// The right card opens `rightCardWidth` (400 pt) wide, measured on the card itself, with the trailing gutter after
    /// it: 4 pt while the cards float (1440 and 1280 pt), none edge to edge (979 pt, where opening it collapses the
    /// list pane). K8 read 396 pt at 1280 x 800 on 2026-11-18, when the card's item was 400 pt and the card inset the
    /// gutter inside it.
    @Test(arguments: [(CGFloat(1440), CGFloat(900), CGFloat(4)), (1280, 800, 4), (979, 720, 0)])
    func rightCardOpensAtItsDefaultWidth(width: CGFloat, height: CGFloat, gutter: CGFloat) throws {
        // Arrange
        let scene = try AppScene()
        defer { withExtendedLifetime(scene) {} }
        let controller = MainWindowController(parts: scene.parts)
        let window = try #require(controller.window)
        controller.present()
        window.setContentSize(NSSize(width: width, height: height))
        window.layoutIfNeeded()

        // Act
        controller.split.showRightCard(true)
        window.layoutIfNeeded()
        let card = controller.shell.rightCard.card.convert(controller.shell.rightCard.card.bounds, to: nil)
        let stacked = controller.split.rightCardStacked

        // Assert
        #expect(!stacked)
        #expect(abs(card.width - 400) < 0.5, "the right card is \(card.width) pt wide at \(width) x \(height)")
        #expect(abs(width - card.maxX - gutter) < 0.5, "\(card) in a window \(width) wide")
    }

    /// Below 980 pt the shell goes edge to edge: no bottom gutter, the conversation card meets the list pane and the
    /// trailing edge, and the list pane takes the edge-to-edge corners; at 980 pt it floats.
    @Test func shellGoesEdgeToEdgeBelowTheThreshold() throws {
        // Arrange
        let scene = try AppScene()
        let controller = MainWindowController(parts: scene.parts)
        let window = try #require(controller.window)
        controller.present()

        // Act
        window.setContentSize(NSSize(width: 979, height: 720))
        window.layoutIfNeeded()
        let narrowLayout = controller.shell.layout
        let narrowSplit = controller.split.view.frame
        let narrowField = controller.shell.field.bounds
        let narrowCorners = controller.shell.listPane.corners
        let narrowCard = controller.shell.conversationCard.card.frame
        window.setContentSize(NSSize(width: 980, height: 720))
        window.layoutIfNeeded()
        let wideLayout = controller.shell.layout

        // Assert
        #expect(narrowLayout == .edgeToEdge)
        #expect(narrowSplit.height == narrowField.height - 40, "\(narrowSplit) in \(narrowField)")
        #expect(narrowCorners == .edgeToEdge)
        #expect(narrowCard.minX == 0)
        #expect(wideLayout == .floating)
    }

    /// Nothing is drawn at the list pane's divider: in light the conversation card's first column of pixels after the
    /// list pane is the card's own fill, the same as 10 pt into the card, as Slack's sidebar meets its conversation
    /// with no line (3.3.3's `dividersAreInvisibleAndDraggable`, its render half). The split view draws no divider of
    /// its own, and the system's sidebar glass around the list pane would otherwise draw a 1 pt edge there.
    @Test func dividersDrawNothing() throws {
        // Arrange
        let scene = try AppScene()
        let controller = MainWindowController(parts: scene.parts)
        let window = try #require(controller.window)
        controller.present()
        window.setContentSize(NSSize(width: 1440, height: 900))
        controller.split.showRightCard(true)
        window.layoutIfNeeded()
        let splitView = controller.split.splitView
        let divider = try #require(splitView.arrangedSubviews.first).frame.maxX
        window.appearance = NSAppearance(named: .aqua)

        // Act
        let rep = try #require(splitView.bitmapImageRepForCachingDisplay(in: splitView.bounds))
        splitView.cacheDisplay(in: splitView.bounds, to: rep)
        let scale = CGFloat(rep.pixelsWide) / splitView.bounds.width
        let row = rep.pixelsHigh / 2
        let first = try #require(rep.colorAt(x: Int((divider + 0.25) * scale), y: row))
        let inside = try #require(rep.colorAt(x: Int((divider + 10) * scale), y: row))

        // Assert
        #expect(splitView.dividerThickness == 0)
        #expect(first == inside, "\(first) against \(inside)")
        #expect(first.alphaComponent == 1)
    }

    /// Every view in `root`'s tree, `root` first.
    static func views(in root: NSView) -> [NSView] {
        [root] + root.subviews.flatMap(views(in:))
    }

    /// A drag of the list pane's divider stops at 181 and 451 pt, Slack's sidebar's limits (3.3.3's cases; the drags
    /// themselves are `ShellPaneLimitsTests`').
    @Test func listPaneStopsAtItsLimits() {
        // Arrange
        let proposed: [CGFloat] = [56, 150, 180, 181, 230, 451, 500]

        // Act
        let widths = proposed.map(MainSplitViewController.constrainedListWidth)

        // Assert
        #expect(widths == [181, 181, 181, 181, 230, 451, 451])
    }

    /// In a window too narrow for the thread beside the conversation, opening it keeps the list pane and puts the card in
    /// the conversation's place with a back button, as Slack's full-pane thread does; closing it brings the conversation
    /// back. A wide window keeps the card beside the conversation with its close button.
    @Test func aNarrowWindowStacksTheThreadBesideTheList() throws {
        // Arrange
        let scene = try AppScene()
        let controller = MainWindowController(parts: scene.parts)
        let window = try #require(controller.window)
        controller.present()
        let split = controller.split
        let header = controller.threadCard.header

        // Act
        window.setContentSize(NSSize(width: 865, height: 800))
        window.layoutIfNeeded()
        split.showRightCard(true)
        let listKept = !split.listItem.isCollapsed
        let stacked = split.rightCardStacked
        let headerStacked = header.stacked && !header.back.isHidden && header.close.isHidden
        split.showRightCard(false)
        let conversationBack = !split.conversationItem.isCollapsed && !header.stacked
        window.setContentSize(NSSize(width: 1399, height: 800))
        window.layoutIfNeeded()
        split.showRightCard(true)
        let besideWhenWide = !split.rightCardStacked && !header.stacked && !header.close.isHidden
        split.showRightCard(false)

        // Assert
        #expect(listKept)
        #expect(stacked)
        #expect(headerStacked)
        #expect(conversationBack)
        #expect(besideWhenWide)
    }

    /// The rail stays where it is when the list pane collapses, and the conversation card then starts right after it,
    /// taking the container's leading corners.
    @Test func railStaysWhenListPaneCollapses() throws {
        // Arrange
        let scene = try AppScene()
        let controller = MainWindowController(parts: scene.parts)
        let window = try #require(controller.window)
        controller.present()
        window.setContentSize(NSSize(width: 1440, height: 900))
        window.layoutIfNeeded()
        let railBefore = controller.shell.rail.frame

        // Act
        controller.split.toggleListPane()
        window.layoutIfNeeded()
        controller.split.view.layoutSubtreeIfNeeded()
        let card = controller.shell.conversationCard.card.convert(controller.shell.conversationCard.card.bounds, to: nil)

        // Assert
        #expect(controller.shell.rail.frame == railBefore)
        #expect(controller.shell.field.subviews.contains { $0 === controller.shell.rail })
        #expect(abs(card.minX - 70) < 0.5)
        #expect(controller.shell.conversationCard.card.appliedRadii.topLeading == 6)
    }

    /// A store error at the minimum size draws one heading, one reason and its prescribed action.
    @Test(arguments: [false, true])
    func storePageDrawsItsReasonOnce(newerVersion: Bool) throws {
        // Arrange
        let scene = try AppScene()
        let controller = MainWindowController(parts: scene.parts)
        let window = try #require(controller.window)
        window.appearance = NSAppearance(named: newerVersion ? .aqua : .darkAqua)
        controller.present()
        window.setContentSize(NSSize(width: 760, height: 480))
        var quits = 0

        // Act
        if newerVersion {
            controller.showNewerVersionPage { quits += 1 }
        } else {
            controller.showStoreUnavailable(AppCopy.storeUnavailable)
        }
        window.layoutIfNeeded()
        let page = try #require(controller.storePage)
        let reason = newerVersion ? AppCopy.olderVersion : AppCopy.storeUnavailable
        let labels = Self.views(in: controller.pane.view).compactMap { $0 as? NSTextField }.filter { !$0.isHiddenOrHasHiddenAncestor }
        let visibleReason = labels.filter { $0.stringValue == reason }.count
        let visibleHeading = labels.filter { $0.stringValue == page.headlineLabel.stringValue }.count
        let outsidePage = labels.filter { !$0.isDescendant(of: page) }.count
        let action = page.primary?.title
        if newerVersion { page.primary?.performClick(nil) }
        controller.showStatus(AppCopy.noRoomSelected)

        // Assert
        #expect(visibleReason == 1 && visibleHeading == 1 && outsidePage == 0)
        #expect(action == (newerVersion ? AppCopy.quit : AppCopy.openStorageSettings))
        #expect(quits == (newerVersion ? 1 : 0))
        #expect(!controller.pane.body.isHiddenOrHasHiddenAncestor && controller.storePage == nil)
    }

    /// The full page of a store that cannot open follows Increase Contrast ([S31], 2.6): in a dark window with the
    /// display options' contrast increased, its sentence takes `metaText`'s high-contrast dark value, not the standard
    /// dark one, as every other surface of the shell does.
    @Test func storePageFollowsIncreaseContrast() throws {
        // Arrange
        let scene = try AppScene()
        var parts = scene.parts
        parts.displayOptions = .fixed(DisplayOptions(contrast: .increased))
        let controller = MainWindowController(parts: parts)
        let window = try #require(controller.window)
        window.appearance = NSAppearance(named: .darkAqua)
        controller.present()

        // Act
        controller.showStoreUnavailable(AppCopy.storeUnavailable)
        let page = try #require(controller.storePage)
        let label = try AttributedString(try #require(page.sentenceLabels.first).attributedStringValue, including: \.appKit)
        let colour = label.runs.first?.appKit.foregroundColor
        var sentence: UInt32?
        page.effectiveAppearance.performAsCurrentDrawingAppearance {
            sentence = colour?.usingColorSpace(.sRGB).map { SRGBValue(red: $0.redComponent, green: $0.greenComponent, blue: $0.blueComponent).hex }
        }

        // Assert
        #expect(FabricColor.resolved(.metaText, in: .highContrastDark) != FabricColor.resolved(.metaText, in: .dark))
        #expect(sentence == FabricColor.resolved(.metaText, in: .highContrastDark).hex)
    }

    /// The store page follows the window while it is up ([S31], 2.6): shown in a dark window at standard contrast, then
    /// Increase Contrast turned on gives its sentence `metaText`'s high-contrast dark value and its button the
    /// high-contrast `primaryGreen`; the window turning light gives the high-contrast light value; Increase Contrast
    /// turned off again gives the standard light values. The page is the one shown first throughout.
    @Test func storePageFollowsAppearanceAndContrastWhileUp() throws {
        // Arrange
        let scene = try AppScene()
        var parts = scene.parts
        let options = DisplayOptionsSource.fixed(DisplayOptions(contrast: .standard))
        parts.displayOptions = options
        let controller = MainWindowController(parts: parts)
        let window = try #require(controller.window)
        window.appearance = NSAppearance(named: .darkAqua)
        controller.present()
        controller.showStoreUnavailable(AppCopy.storeUnavailable)
        let page = try #require(controller.storePage)
        func drawn() throws -> (sentence: UInt32?, bezel: UInt32?) {
            let label = try AttributedString(try #require(page.sentenceLabels.first).attributedStringValue, including: \.appKit)
            let colour = label.runs.first?.appKit.foregroundColor
            var sentence: UInt32?
            page.effectiveAppearance.performAsCurrentDrawingAppearance {
                sentence = colour?.usingColorSpace(.sRGB).map { SRGBValue(red: $0.redComponent, green: $0.greenComponent, blue: $0.blueComponent).hex }
            }
            let bezel = page.primary?.bezelColor?.usingColorSpace(.sRGB).map { SRGBValue(red: $0.redComponent, green: $0.greenComponent, blue: $0.blueComponent).hex }
            return (sentence, bezel)
        }
        let standardDark = try drawn()

        // Act
        options.set(DisplayOptions(contrast: .increased))
        let increasedDark = try drawn()
        window.appearance = NSAppearance(named: .aqua)
        let increasedLight = try drawn()
        options.set(DisplayOptions(contrast: .standard))
        let standardLight = try drawn()
        let same = controller.storePage === page

        // Assert
        #expect(FabricColor.resolved(.primaryGreen, in: .highContrastDark) != FabricColor.resolved(.primaryGreen, in: .dark))
        #expect(standardDark.sentence == FabricColor.resolved(.metaText, in: .dark).hex)
        #expect(standardDark.bezel == FabricColor.resolved(.primaryGreen, in: .dark).hex)
        #expect(increasedDark.sentence == FabricColor.resolved(.metaText, in: .highContrastDark).hex)
        #expect(increasedDark.bezel == FabricColor.resolved(.primaryGreen, in: .highContrastDark).hex)
        #expect(increasedLight.sentence == FabricColor.resolved(.metaText, in: .highContrastLight).hex)
        #expect(increasedLight.bezel == FabricColor.resolved(.primaryGreen, in: .highContrastLight).hex)
        #expect(standardLight.sentence == FabricColor.resolved(.metaText, in: .light).hex)
        #expect(standardLight.bezel == FabricColor.resolved(.primaryGreen, in: .light).hex)
        #expect(same)
    }

    /// The toolbar follows window resizing and stays in place when the sidebar opens and closes; a wider window widens the
    /// list pane, as Slack's sidebar takes its share of the window, and the search still starts where the conversation does.
    @Test func globalToolbarStaysInPlaceWhenTogglingTheSidebar() throws {
        // Arrange
        let scene = try AppScene()
        let controller = MainWindowController(parts: scene.parts)
        let window = try #require(controller.window)
        controller.present()
        window.setContentSize(NSSize(width: 1300, height: 900))
        window.layoutIfNeeded()
        let band = controller.toolbar.band
        let open = (leading: band.contentLeading, width: band.windowWidth)

        // Act
        controller.perform(.toggleSidebar)
        window.layoutIfNeeded()
        controller.split.view.layoutSubtreeIfNeeded()
        let collapsed = (pane: controller.split.listItem.isCollapsed, leading: band.contentLeading)
        controller.perform(.toggleSidebar)
        window.layoutIfNeeded()
        controller.split.view.layoutSubtreeIfNeeded()
        let reopened = (pane: controller.split.listItem.isCollapsed, leading: band.contentLeading)
        let card = controller.shell.conversationCard.card
        let reopenedCard = card.convert(card.bounds, to: nil)
        window.setContentSize(NSSize(width: 1500, height: 900))
        window.layoutIfNeeded()
        controller.split.view.layoutSubtreeIfNeeded()
        let wider = (width: band.windowWidth, leading: band.contentLeading, card: card.convert(card.bounds, to: nil))
        band.help.performClick(nil)
        let helpOpened = controller.statistics.helpOpened

        // Assert
        #expect(open.leading > 70)
        #expect(open.width == 1300)
        #expect(ToolbarBandView.searchLeading(contentLeading: open.leading) == open.leading)
        #expect(collapsed.pane)
        #expect(collapsed.leading == open.leading)
        #expect(reopened.pane == false)
        #expect(reopened.leading == open.leading)
        #expect(abs(reopenedCard.minX - reopened.leading) < 0.5)
        #expect(wider.width == 1500)
        #expect(wider.leading > open.leading && abs(wider.card.minX - wider.leading) < 0.5, "\(wider)")
        #expect(helpOpened == 1)
    }

    /// In a right-to-left language the shell mirrors with the band over it (DESIGN.md 3.0, 3.3.2, 3.3.3), every view of
    /// the window taking the right-to-left direction as a right-to-left language gives each one. At 1440 x 900 the rail
    /// runs along the window's right edge, the list pane meets it on its left, rounded at its right-hand corners, the
    /// conversation card runs from the list pane to 4 pt before the window's left edge, and the field's glows mirror.
    /// The band, placing its parts from what the shell tells it, starts the search field where the conversation starts:
    /// the field's right edge is the card's right edge, and Back and Forward sit over the list pane, not the
    /// conversation. With the right card open it takes the left end, 4 pt from the edge; with the list pane collapsed
    /// the card starts at the rail. Toolbar items do not lay out offscreen (3.3.2), so a band of the window's width,
    /// right to left, places what the window's band heard.
    @Test func rightToLeftMirrorsTheShell() throws {
        // Arrange
        let scene = try AppScene()
        let controller = MainWindowController(parts: scene.parts)
        let window = try #require(controller.window)
        let field = try #require(window.contentView)
        Self.give(.rightToLeft, to: field)
        controller.present()
        window.setContentSize(NSSize(width: 1440, height: 900))
        Self.give(.rightToLeft, to: field)
        window.layoutIfNeeded()
        controller.split.view.layoutSubtreeIfNeeded()
        let shell = controller.shell
        func inWindow(_ view: NSView) -> CGRect {
            view.convert(view.bounds, to: nil)
        }

        // Act
        let rail = shell.rail.frame
        let splitFrame = controller.split.view.frame
        let list = inWindow(controller.split.listItem.viewController.view)
        let card = inWindow(shell.conversationCard.card)
        let heard = (leading: controller.toolbar.band.contentLeading, width: controller.toolbar.band.windowWidth)
        let bandWindow = NSWindow(contentRect: CGRect(x: 0, y: 0, width: heard.width, height: 200), styleMask: [.borderless], backing: .buffered, defer: true)
        let band = ToolbarBandView()
        band.userInterfaceLayoutDirection = .rightToLeft
        band.frame = CGRect(x: 0, y: 0, width: heard.width, height: 28)
        bandWindow.contentView?.addSubview(band)
        band.contentLeading = heard.leading
        band.windowWidth = heard.width
        band.layoutSubtreeIfNeeded()
        controller.split.showRightCard(true)
        Self.give(.rightToLeft, to: field)
        window.layoutIfNeeded()
        controller.split.view.layoutSubtreeIfNeeded()
        let openCard = inWindow(shell.conversationCard.card)
        let rightCard = inWindow(shell.rightCard.card)
        controller.split.showRightCard(false)
        controller.split.toggleListPane()
        window.layoutIfNeeded()
        controller.split.view.layoutSubtreeIfNeeded()
        let collapsedCard = inWindow(shell.conversationCard.card)

        // Assert
        let listWidth = MainSplitViewController.listWidth(forWindowWidth: 1440)
        #expect(rail == CGRect(x: 1370, y: 40, width: 70, height: 860))
        #expect(splitFrame == CGRect(x: 0, y: 40, width: 1370, height: 856))
        #expect(abs(list.maxX - 1370) < 0.5 && abs(list.minX - (1370 - listWidth)) < 0.5, "\(list)")
        #expect(abs(card.maxX - list.minX) < 0.5 && abs(card.minX - 4) < 0.5, "\(card)")
        let clipOutline = (shell.listPane.clip.layer?.mask as? CAShapeLayer)?.path
        let clipSize = shell.listPane.clip.bounds.size
        #expect(clipOutline?.contains(CGPoint(x: 1, y: clipSize.height - 1)) == true)
        #expect(clipOutline?.contains(CGPoint(x: clipSize.width - 1, y: clipSize.height - 1)) == false)
        #expect(shell.fieldState.direction == .rightToLeft)
        #expect(heard.leading == 70 + listWidth && heard.width == 1440)
        #expect(abs(band.searchField.frame.maxX - card.maxX) < 0.5, "\(band.searchField.frame) \(card)")
        #expect(band.forward.frame.minX >= card.maxX && band.back.frame.maxX <= list.maxX, "\(band.forward.frame) \(band.back.frame)")
        #expect(abs(rightCard.minX - 4) < 0.5 && abs(openCard.minX - rightCard.maxX) < 0.5, "\(openCard) \(rightCard)")
        #expect(abs(collapsedCard.maxX - rail.minX) < 0.5, "\(collapsedCard)")
        withExtendedLifetime(bandWindow) {}
    }

    /// Gives `view` and every view under it `direction`, as a language read in that direction gives every view from its
    /// making, and marks each for layout and display. A view the window makes later (the right card's, when it first
    /// opens) needs it given again.
    static func give(_ direction: NSUserInterfaceLayoutDirection, to view: NSView) {
        view.userInterfaceLayoutDirection = direction
        view.needsLayout = true
        view.needsDisplay = true
        for subview in view.subviews {
            give(direction, to: subview)
        }
    }

    /// Stand-in controllers registered in the conversation card's slots appear in the card: the header at the top, 87
    /// pt tall while a conversation shows (Slack's two rows); the composer at the bottom; the overlay from the header's
    /// foot down.
    @Test func contentPaneSlotsHostRegisteredViews() throws {
        // Arrange
        let scene = try AppScene()
        let controller = MainWindowController(parts: scene.parts)
        let window = try #require(controller.window)
        controller.present()
        window.setContentSize(NSSize(width: 1440, height: 900))
        let composer = SlotContent()
        let overlay = SlotContent()

        // Act
        controller.slots.fill(.composer, with: composer)
        controller.slots.fill(.overlay, with: overlay)
        controller.conversationCard.showsHeader = true
        window.layoutIfNeeded()
        controller.conversationCard.view.layoutSubtreeIfNeeded()
        let card = controller.conversationCard.view.bounds
        let header = try #require(controller.slots.controller(in: .header)).view.frame
        controller.slots.clear(.overlay)

        // Assert
        #expect(header == CGRect(x: 0, y: 0, width: card.width, height: 87))
        #expect(composer.view.frame.maxY == card.height)
        #expect(overlay.view.frame.minY == 87)
        #expect(overlay.parent == nil)
        #expect(composer.view.isDescendant(of: controller.shell.conversationCard.card))
    }

    /// The right card's own header is Slack's side pane header, 51 pt (the title row and its hairline) with its top level
    /// with the conversation header's, and shows the title it is given; a header registered in the card's header slot
    /// takes its place at the same frame, and a registered composer sits at the card's foot with the body ending above
    /// it; its close button closes the card.
    @Test func sideCardSlotsHostRegisteredViews() throws {
        // Arrange
        let scene = try AppScene()
        let controller = MainWindowController(parts: scene.parts)
        let window = try #require(controller.window)
        controller.present()
        window.setContentSize(NSSize(width: 1440, height: 900))
        controller.conversationCard.showsHeader = true
        let side = controller.sideCard
        let header = SlotContent()
        let composer = SlotContent()

        // Act
        side.header.show(title: "Threads")
        controller.split.showRightCard(true)
        window.layoutIfNeeded()
        side.view.layoutSubtreeIfNeeded()
        controller.conversationCard.view.layoutSubtreeIfNeeded()
        let ownHeader = side.header.convert(side.header.bounds, to: nil)
        let conversationHeader = try #require(controller.slots.controller(in: .header)).view
        let conversationTop = conversationHeader.convert(conversationHeader.bounds, to: nil).maxY
        side.slots.fill(.header, with: header)
        side.slots.fill(.composer, with: composer)
        side.view.layoutSubtreeIfNeeded()
        let card = side.view.bounds
        let ownHeaderHidden = side.header.isHidden
        side.header.close.performClick(nil)

        // Assert
        #expect(ownHeader.height == 51)
        #expect(abs(ownHeader.maxY - conversationTop) < 0.5)
        #expect(side.header.title == "Threads")
        #expect(header.view.frame == CGRect(x: 0, y: 0, width: card.width, height: 51))
        #expect(ownHeaderHidden)
        #expect(composer.view.frame.maxY == card.height)
        #expect(side.body.view.frame.minY == 51)
        #expect(side.body.view.frame.maxY == composer.view.frame.minY)
        #expect(controller.split.isRightCardShown == false)
    }

    /// Escape with focus inside the right card closes it: the cancel command sent from the card's body travels up
    /// the responder chain to the card; sent from the conversation card, it leaves the right card open.
    @Test func escapeClosesTheRightCardFromInsideIt() throws {
        // Arrange
        let scene = try AppScene()
        let controller = MainWindowController(parts: scene.parts)
        let window = try #require(controller.window)
        controller.present()
        window.setContentSize(NSSize(width: 1440, height: 900))
        controller.split.showRightCard(true)
        window.layoutIfNeeded()
        let cancel = #selector(NSResponder.cancelOperation(_:))

        // Act
        _ = controller.conversationCard.view.tryToPerform(cancel, with: nil)
        let openAfterConversationEscape = controller.split.isRightCardShown
        let handled = controller.sideCard.body.view.tryToPerform(cancel, with: nil)

        // Assert
        #expect(openAfterConversationEscape)
        #expect(handled)
        #expect(controller.split.isRightCardShown == false)
    }
}

/// A controller a slot holds in a check.
final class SlotContent: NSViewController {
    /// A plain view.
    override func loadView() {
        view = NSView(frame: NSRect(x: 0, y: 0, width: 200, height: 40))
    }
}
