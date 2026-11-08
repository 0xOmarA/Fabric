import AppKit
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricStore
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// The main window's shell as the production composition builds it (DESIGN.md 3.3, C16, CR-W14-1): the chrome, the three
/// split items, the toolbar and its states, the title chip's geometry and clicks, the content-pane slots and the window's
/// title. Windows stay off screen; geometry is read back from the laid-out views.
@MainActor
@Suite(.serialized, .scratchDirectory, .timeLimit(.minutes(2)))
struct WindowShellTests {
    /// The window has 3.3's chrome: full-size content under a hidden title, the unified toolbar with no separator, a
    /// toolbar that cannot be customised and shows icons only, the chip as its centred item, and with no conversation
    /// only Filter, the sidebar's tracking separator and Compose.
    @Test func mainWindowChromeMatchesMessages() throws {
        // Arrange
        let scene = try AppScene()
        let controller = MainWindowController(parts: scene.parts)
        let window = try #require(controller.window)

        // Act
        controller.present()
        let toolbar = try #require(window.toolbar)
        let identifiers = toolbar.items.map(\.itemIdentifier)
        let filter = controller.toolbar.item(MainToolbar.filter) as? NSMenuToolbarItem
        let compose = controller.toolbar.item(MainToolbar.compose)

        // Assert
        #expect(window is ShellWindow)
        #expect(window.styleMask.contains(.fullSizeContentView))
        #expect(window.styleMask.isSuperset(of: [.titled, .closable, .miniaturizable, .resizable]))
        #expect(window.titleVisibility == .hidden)
        #expect(window.toolbarStyle == .unified)
        #expect(window.titlebarSeparatorStyle == .none)
        #expect(window.title == "Fabric")
        #expect(toolbar.allowsUserCustomization == false)
        #expect(toolbar.displayMode == .iconOnly)
        #expect(toolbar.centeredItemIdentifiers == [MainToolbar.titleChip])
        #expect(identifiers == [MainToolbar.filter, .sidebarTrackingSeparator, MainToolbar.compose])
        #expect(filter?.showsIndicator == false)
        #expect(compose?.visibilityPriority == .high)
        #expect(window.contentMinSize == NSSize(width: 760, height: 480))
    }

    /// The split view holds the sidebar (320 pt, 96 to 420, collapsible by a window resize), the conversation (400 pt at
    /// least, its safe-area insets not adjusted) and the details panel (300 pt, collapsed), every item without a
    /// titlebar separator, and a thin divider.
    @Test func splitItemsAreSidebarContentInspector() throws {
        // Arrange
        let scene = try AppScene()
        let controller = MainWindowController(parts: scene.parts)

        // Act
        controller.present()
        controller.window?.layoutIfNeeded()
        let split = controller.split
        let items = split.splitViewItems

        // Assert
        #expect(items.map(\.behavior) == [.sidebar, .default, .inspector])
        #expect(items.allSatisfy { $0.titlebarSeparatorStyle == .none })
        #expect(split.sidebarItem.minimumThickness == 96)
        #expect(split.sidebarItem.maximumThickness == 420)
        #expect(split.sidebarItem.canCollapseFromWindowResize)
        #expect(abs(split.sidebarItem.viewController.view.frame.width - 320) <= 1)
        #expect(split.contentItem.automaticallyAdjustsSafeAreaInsets == false)
        #expect(split.contentItem.minimumThickness == 400)
        #expect(split.inspectorItem.isCollapsed)
        #expect(split.inspectorItem.minimumThickness == 300)
        #expect(split.splitView.dividerStyle == .thin)
    }

    /// Opening Details narrows the conversation by the panel's 300 pt (a column, not an overlay); in a 760 pt window it
    /// first collapses the sidebar, so the conversation keeps 400 pt and Show Sidebar appears in the toolbar.
    @Test func detailsPanelResizesTheTranscript() throws {
        // Arrange
        let scene = try AppScene()
        let controller = MainWindowController(parts: scene.parts)
        controller.present()
        let window = try #require(controller.window)
        window.layoutIfNeeded()
        let before = controller.pane.view.frame.width

        // Act
        controller.split.showInspector(true)
        window.layoutIfNeeded()
        let opened = controller.pane.view.frame.width
        let panel = controller.inspector.view.frame.width
        controller.split.showInspector(false)
        window.setContentSize(NSSize(width: 760, height: 480))
        window.layoutIfNeeded()
        controller.split.showInspector(true)
        window.layoutIfNeeded()
        let narrow = controller.pane.view.frame.width

        // Assert
        #expect(abs(before - opened - 300) <= 1)
        #expect(abs(panel - 300) <= 1)
        #expect(controller.split.sidebarItem.isCollapsed)
        #expect(narrow >= 400)
        #expect(controller.toolbar.currentIdentifiers.first == .toggleSidebar)
    }

    /// A sidebar divider position below 220 pt snaps to the narrow 96 pt [S4]; 220 pt and above stay where the drag puts
    /// them.
    @Test func sidebarSnapsToNarrowBelow220() throws {
        // Arrange
        let scene = try AppScene()
        let controller = MainWindowController(parts: scene.parts)
        controller.present()
        let split = controller.split

        // Act
        let positions = [150, 219, 100, 220, 230].map { split.splitView(split.splitView, constrainSplitPosition: CGFloat($0), ofSubviewAt: 0) }
        let otherDivider = split.splitView(split.splitView, constrainSplitPosition: 150, ofSubviewAt: 1)

        // Assert
        #expect(positions == [96, 96, 96, 220, 230])
        #expect(otherDivider == 150)
        #expect(split.snaps == 3)
    }

    /// The three slots take their controllers where 3.3 puts them: the card as a top accessory and the composer as a
    /// bottom accessory of the conversation's item, both applying no content insets of their own, and the overlay in
    /// front of the transcript; clearing a slot takes its controller out.
    @Test func contentPaneSlotsHostComposerCardAndOverlay() throws {
        // Arrange
        let scene = try AppScene()
        let controller = MainWindowController(parts: scene.parts)
        controller.present()
        let card = SlotContent()
        let composer = SlotContent()
        let overlay = SlotContent()

        // Act
        controller.slots.fill(.statusCard, with: card)
        controller.slots.fill(.composer, with: composer)
        controller.slots.fill(.overlay, with: overlay)
        let top = controller.split.contentItem.topAlignedAccessoryViewControllers
        let bottom = controller.split.contentItem.bottomAlignedAccessoryViewControllers
        let front = controller.pane.view.subviews.last
        controller.slots.clear(.composer)
        controller.slots.clear(.overlay)

        // Assert
        #expect(top.count == 1 && top.first?.children.first === card)
        #expect(bottom.count == 1 && bottom.first?.children.first === composer)
        #expect(top.allSatisfy { $0.automaticallyAppliesContentInsets == false })
        #expect(bottom.allSatisfy { $0.automaticallyAppliesContentInsets == false })
        #expect(front === overlay.view)
        #expect(controller.split.contentItem.bottomAlignedAccessoryViewControllers.isEmpty)
        #expect(overlay.parent == nil)
        #expect(controller.slots.controller(in: .overlay) == nil)
        #expect(controller.slots.controller(in: .statusCard) === card)
    }

    /// The window's title, the chip's name and the chip item's label are the shown conversation's name, and "Fabric" with
    /// none shown; the chip and the conversation's toolbar items come and go with it.
    @Test func windowTitleIsTheConversationName() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 2)
        let before = open.window.window?.title

        // Act
        open.session.open(open.rooms[1], origin: .keyboard)
        let shownTitle = open.window.window?.title
        let chipName = open.window.chip.content.name
        let label = open.window.toolbar.item(MainToolbar.titleChip)?.label
        let identifiers = open.window.toolbar.currentIdentifiers
        open.session.showNoRoom()
        let after = open.window.window?.title
        let identifiersAfter = open.window.toolbar.currentIdentifiers
        await open.close()

        // Assert
        #expect(before == "Fabric")
        #expect(shownTitle == "Room 1")
        #expect(chipName == "Room 1")
        #expect(label == "Room 1")
        #expect(identifiers.contains(MainToolbar.titleChip))
        #expect(identifiers.last == .inspectorTrackingSeparator)
        #expect(after == "Fabric")
        #expect(identifiersAfter == [MainToolbar.filter, .sidebarTrackingSeparator, MainToolbar.compose])
    }

    /// The chip is 3.3's and C16's: a 40 pt avatar from 7.5 to 47.5 pt below the window's top over a 29 pt capsule from
    /// 44 to 73 pt, centred on the conversation within 1 pt, and still centred on it when Details narrows it.
    @Test func titleChipGeometryMatchesReference() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        open.session.open(open.rooms[0], origin: .keyboard)
        let window = try #require(open.window.window)
        window.layoutIfNeeded()

        // Act
        let closed = ChipReading(controller: open.window, window: window)
        open.window.split.showInspector(true)
        window.layoutIfNeeded()
        let withDetails = ChipReading(controller: open.window, window: window)
        await open.close()

        // Assert
        for reading in [closed, withDetails] {
            #expect(abs(reading.avatarTop - 7.5) <= 0.5)
            #expect(abs(reading.avatarHeight - 40) <= 0.5)
            #expect(abs(reading.capsuleTop - 44) <= 0.5)
            #expect(abs(reading.capsuleBottom - 73) <= 0.5)
            #expect(abs(reading.chipCentre - reading.contentCentre) <= 1)
        }
        #expect(abs(closed.contentCentre - withDetails.contentCentre) >= 100)
    }

    /// A mouse-down on the avatar's top (10 pt below the window's top), its bottom (45 pt) and the capsule below the
    /// toolbar row (60 pt) all reach the chip, through the window's routing, and toggle Details; a mouse-down at 60 pt
    /// beside the chip does not; the chip never lets a click move the window.
    @Test func titleChipTakesClicksInItsOverhang() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        open.session.open(open.rooms[0], origin: .keyboard)
        let window = try #require(open.window.window as? ShellWindow)
        window.layoutIfNeeded()
        let reading = ChipReading(controller: open.window, window: window)
        let top = window.frame.height

        // Act
        for depth in [10.0, 45.0, 60.0] {
            if let event = Self.mouseDown(at: NSPoint(x: reading.chipCentre, y: top - depth), in: window) {
                window.sendEvent(event)
            }
        }
        if let beside = Self.mouseDown(at: NSPoint(x: reading.chipCentre + 200, y: top - 60), in: window) {
            window.sendEvent(beside)
        }
        let activations = open.window.chip.activations
        let routed = window.chipRoutings
        await open.close()

        // Assert
        #expect(activations == 3)
        #expect(routed == 3)
        #expect(open.window.chip.mouseDownCanMoveWindow == false)
    }

    /// A left mouse-down at `point` of `window`.
    static func mouseDown(at point: NSPoint, in window: NSWindow) -> NSEvent? {
        NSEvent.mouseEvent(
            with: .leftMouseDown, location: point, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0,
            clickCount: 1, pressure: 1)
    }
}

/// The chip's frames read from the laid-out window, in points below the window's top edge.
@MainActor
struct ChipReading {
    /// The avatar's top.
    let avatarTop: CGFloat
    /// The avatar's height.
    let avatarHeight: CGFloat
    /// The capsule's top.
    let capsuleTop: CGFloat
    /// The capsule's bottom.
    let capsuleBottom: CGFloat
    /// The chip's horizontal centre in window coordinates.
    let chipCentre: CGFloat
    /// The conversation pane's horizontal centre in window coordinates.
    let contentCentre: CGFloat

    /// The reading of `controller`'s chip in `window`.
    init(controller: MainWindowController, window: NSWindow) {
        let chip = controller.chip
        let top = window.frame.height
        let avatar = chip.convert(chip.avatarFrame, to: nil)
        let capsule = chip.convert(chip.capsuleFrame, to: nil)
        let pane = controller.pane.view.convert(controller.pane.view.bounds, to: nil)
        avatarTop = top - avatar.maxY
        avatarHeight = avatar.height
        capsuleTop = top - capsule.maxY
        capsuleBottom = top - capsule.minY
        chipCentre = capsule.midX
        contentCentre = pane.midX
    }
}

/// A controller a slot holds in a check.
final class SlotContent: NSViewController {
    /// A plain view.
    override func loadView() {
        view = NSView(frame: NSRect(x: 0, y: 0, width: 200, height: 40))
    }
}
