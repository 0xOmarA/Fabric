import AppKit
import FabricAppRole
import FabricCore
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// The production window's static key-view loop (DESIGN.md 3.0, 3.32.5): the `nextKeyView` chain Full Keyboard Access
/// and the key-view audits follow reaches every control the window draws and comes back to where it started, region
/// after region in 3.32.5's order: the toolbar, the rail (account tile, tabs, space tiles, +, own avatar), the list
/// pane, the conversation card (header, tabs, transcript, then the composer's text view before its buttons) and the
/// right card. `tabWalksAClosedLoopThroughTheRegions` walks the same chain with real Tab presses.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct KeyViewLoopCompositionTests {
    /// With a conversation shown and its thread open in the right card, the chain from the toolbar's Back reaches every
    /// enabled control that shows, the toolbar's and both composers' included, closes, and runs through the regions in
    /// 3.32.5's order; in the conversation card the header's buttons come before the tabs, the tabs before the
    /// transcript, the transcript before the composer, and the composer's text view before its buttons.
    /// The card's slide keeps pictures of the old layout up until Core Animation ends it; the loop is read at rest.
    @Test func keyViewLoopReachesEveryControl() async throws {
        // Arrange
        let open = try await ThreadCardCompositionTests.launch(replies: 2)
        try await ThreadCardCompositionTests.openFromRepliesBar(open, rows: 3)
        let controller = open.window
        let window = try #require(controller.window)
        controller.shell.cancelRightCardTransition()

        // Act
        window.layoutIfNeeded()
        let findings = KeyViewLoopCheck.findings(of: controller)
        let walk = KeyViewLoopCheck.walk(from: controller.toolbar.band.back)
        let regions = KeyViewLoopCheck.regions(of: walk.stops, in: controller)
        let outside = walk.stops.filter { KeyViewLoopCheck.region(of: $0, in: controller) == .other }.map { stop in
            "\(type(of: stop)) \(stop.accessibilityLabel() ?? "") \(stop.toolTip ?? "")"
        }
        let order = KeyViewLoopCheck.places(
            of: [controller.header.tabs.first, controller.timeline.table, controller.pane.composer?.textView, controller.pane.composerSurface.sendButton],
            in: walk.stops)
        let headerButtons = walk.stops.enumerated().filter { stop in
            stop.element.isDescendant(of: controller.header) && !controller.header.tabs.contains { $0 === stop.element }
        }
        await open.close()

        // Assert
        #expect(findings.isEmpty, "\(findings.joined(separator: "\n"))")
        #expect(walk.closed)
        #expect(regions == [.toolbar, .rail, .list, .conversation, .composer, .rightCard], "\(regions) \(outside)")
        #expect(order.allSatisfy { $0 != nil } && order == order.sorted { ($0 ?? 0) < ($1 ?? 0) }, "\(order)")
        #expect(!headerButtons.isEmpty && headerButtons.allSatisfy { $0.offset < (order[0] ?? 0) }, "\(headerButtons.map(\.offset)) \(order)")
    }

    /// With a space, the rail's stops run as 3.32.5 lists them: the account tile, the Home, DMs and Mentions tabs, the
    /// space tiles from the top under them, then the + and the own avatar.
    @Test func keyViewLoopRunsThroughTheRailInItsOrder() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 2, space: "Climbing Club", spaceChildren: [0])
        let controller = open.window
        let rail = controller.shell.rail
        await open.scene.settle { rail.showsSpaces }
        let window = try #require(controller.window)

        // Act
        window.layoutIfNeeded()
        let walk = KeyViewLoopCheck.walk(from: rail.accountTile)
        let railStops = walk.stops.filter { KeyViewLoopCheck.region(of: $0, in: controller) == .rail && $0 is RailTileButton }
        let spaceTiles = KeyViewLoopCheck.controls(under: rail.spaceRegion).filter { $0 is RailTileButton }
        await open.close()

        // Assert
        #expect(walk.closed)
        #expect(!spaceTiles.isEmpty)
        let expected: [NSView] = [rail.accountTile] + rail.tabTiles + spaceTiles + [rail.createTile, rail.profileTile]
        #expect(railStops.map(ObjectIdentifier.init) == expected.map(ObjectIdentifier.init), "\(railStops.map { $0.accessibilityLabel() ?? "\(type(of: $0))" })")
    }

    /// The check fails on each mistake planted in the production window's chain: a link cut in the middle (the loop
    /// opens and the controls after it go unreached), the list pane's stops moved before the rail's (the regions read
    /// out of order), and a button added after the loop was linked (unreached). Linking the window's loop again clears
    /// each.
    @Test func keyViewLoopCheckFailsOnPlantedMistakes() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 2, messages: 2)
        try await open.showRoomWithRows(open.rooms[0])
        let controller = open.window
        let window = try #require(controller.window)
        window.layoutIfNeeded()
        let clean = KeyViewLoopCheck.findings(of: controller)
        let stops = KeyViewLoopCheck.walk(from: controller.toolbar.band.back).stops
        let cut = try #require(stops.first { KeyViewLoopCheck.region(of: $0, in: controller) == .list })

        // Act
        KeyViewLoop.link([], replacing: [cut])
        let broken = KeyViewLoopCheck.findings(of: controller)
        window.recalculateKeyViewLoop()
        let relinked = KeyViewLoopCheck.findings(of: controller)
        let list = stops.filter { KeyViewLoopCheck.region(of: $0, in: controller) == .list }
        let rest = stops.filter { KeyViewLoopCheck.region(of: $0, in: controller) != .list }
        let railStart = try #require(rest.firstIndex { KeyViewLoopCheck.region(of: $0, in: controller) == .rail })
        KeyViewLoop.link(Array(rest[..<railStart]) + list + Array(rest[railStart...]), replacing: [])
        let misordered = KeyViewLoopCheck.findings(of: controller)
        window.recalculateKeyViewLoop()
        let stray = NSButton(title: "Stray", target: nil, action: nil)
        stray.frame = CGRect(x: 40, y: 40, width: 80, height: 24)
        controller.shell.conversationCard.view.addSubview(stray)
        let unreached = KeyViewLoopCheck.findings(of: controller)
        stray.removeFromSuperview()
        await open.close()

        // Assert
        #expect(clean.isEmpty, "\(clean)")
        #expect(broken.contains { $0.hasPrefix("the loop does not close") }, "\(broken)")
        #expect(broken.contains { $0.hasPrefix("unreached") }, "\(broken)")
        #expect(relinked.isEmpty, "\(relinked)")
        #expect(misordered.contains { $0.hasPrefix("regions out of order") }, "\(misordered)")
        #expect(unreached.contains("unreached: NSButton Stray"), "\(unreached)")
    }
}

/// Reads the production window's key-view chain as Full Keyboard Access follows it: link by link from one view, without
/// AppKit's passing over the views that cannot take focus now, so the check sees the chain itself.
@MainActor
enum KeyViewLoopCheck {
    /// The regions of the main window in the order 3.32.5 gives them.
    enum Region: String, CaseIterable {
        case toolbar, rail, list, conversation, composer, rightCard, other
    }

    /// The most links a walk follows, far beyond any window's stops, so a chain that loops back onto itself ends.
    static let limit = 4_000

    /// The stops from `start`, following each one's next key view until the chain comes back to `start`; `closed` says
    /// whether it did, rather than ending at a view with no next key view or looping back short of `start`.
    static func walk(from start: NSView) -> (stops: [NSView], closed: Bool) {
        var stops = [start]
        var seen: Set<ObjectIdentifier> = [ObjectIdentifier(start)]
        var current = start
        for _ in 0..<limit {
            guard let next = KeyViewLoop.next(after: current) else {
                return (stops, false)
            }
            if next === start {
                return (stops, true)
            }
            guard seen.insert(ObjectIdentifier(next)).inserted else {
                return (stops, false)
            }
            stops.append(next)
            current = next
        }
        return (stops, false)
    }

    /// What is wrong with `controller`'s chain: each enabled control that shows and is never reached (`unreached: Class
    /// label`), a chain that does not close, and regions read out of 3.32.5's order.
    static func findings(of controller: MainWindowController) -> [String] {
        guard let window = controller.window else {
            return ["no window"]
        }
        let walk = walk(from: controller.toolbar.band.back)
        let reached = Set(walk.stops.map(ObjectIdentifier.init))
        var findings: [String] = []
        if !walk.closed {
            findings.append("the loop does not close: it ends at \(type(of: walk.stops.last ?? controller.toolbar.band.back))")
        }
        for control in controls(of: window) where !reached.contains(ObjectIdentifier(control)) {
            findings.append("unreached: \(type(of: control)) \(name(of: control))")
        }
        let regions = regions(of: walk.stops, in: controller)
        let ranks = regions.compactMap { Region.allCases.firstIndex(of: $0) }
        if ranks != ranks.sorted() || Set(regions).count != regions.count {
            findings.append("regions out of order: \(regions.map(\.rawValue))")
        }
        return findings
    }

    /// The regions `stops` pass through, consecutive repeats folded.
    static func regions(of stops: [NSView], in controller: MainWindowController) -> [Region] {
        stops.map { region(of: $0, in: controller) }.reduce(into: []) { folded, region in
            if folded.last != region {
                folded.append(region)
            }
        }
    }

    /// The region `view` sits in.
    static func region(of view: NSView, in controller: MainWindowController) -> Region {
        let shell = controller.shell
        let list = controller.split.listItem
        if view.isDescendant(of: controller.toolbar.band) {
            return .toolbar
        }
        if view.isDescendant(of: controller.pane.composerSurface) {
            return .composer
        }
        if view.isDescendant(of: shell.rightCard.view) {
            return .rightCard
        }
        if view.isDescendant(of: shell.conversationCard.view) {
            return .conversation
        }
        if view.isDescendant(of: list.viewController.view) || list.bottomAlignedAccessoryViewControllers.contains(where: { view.isDescendant(of: $0.view) }) {
            return .list
        }
        if view.isDescendant(of: shell.rail) {
            return .rail
        }
        return .other
    }

    /// Where each of `views` sits among `stops`; nil for one that is absent.
    static func places(of views: [NSView?], in stops: [NSView]) -> [Int?] {
        views.map { view in view.flatMap { view in stops.firstIndex { $0 === view } } }
    }

    /// The controls a keyboard user operates in `window`: every enabled control that shows (labels aside) and every
    /// other view that takes focus, in the content view or in a toolbar item, outside another control. The titlebar's
    /// window buttons are the system's. The sidebar divider is reached by the region shortcuts, covered in
    /// `WindowFocusOrderTests`.
    static func controls(of window: NSWindow) -> [NSView] {
        let roots = [window.contentView].compactMap(\.self) + (window.toolbar?.items.compactMap(\.view) ?? [])
        return roots.flatMap(controls(under:))
    }

    /// The enabled controls and the other views that take focus under `root`, depth first, none inside a control.
    static func controls(under root: NSView) -> [NSView] {
        guard !root.isHidden, !(root is SidebarResizeHandle) else {
            return []
        }
        // A scroll view and its clip view are AppKit's way into the document they show, not stops of their own.
        if root is NSScrollView || root is NSClipView {
            return root.subviews.flatMap(controls(under:))
        }
        if let control = root as? NSControl {
            if let field = control as? NSTextField, !field.isEditable, !field.isSelectable {
                return []
            }
            return control.isEnabled ? [control] : []
        }
        // A custom control (the list header's scope button) takes focus without being an NSControl.
        return (root.acceptsFirstResponder ? [root] : []) + root.subviews.flatMap(controls(under:))
    }

    /// What names `view` in a finding: its accessibility label, or its title.
    static func name(of view: NSView) -> String {
        if let label = view.accessibilityLabel(), !label.isEmpty {
            return label
        }
        return (view as? NSButton)?.title ?? ""
    }
}
