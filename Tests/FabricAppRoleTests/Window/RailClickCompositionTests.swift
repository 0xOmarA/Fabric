import AppKit
import FabricAccount
import FabricComponents
@testable import FabricAppRole
import FabricCore
import FabricNotify
import FabricPresentation
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// The rail's items clicked where a mouse lands, in the production window (DESIGN.md 3.5.1, 3.5.6): the window's hit
/// test from each item's centre must reach the item, and its press must change what the list pane shows, so an item
/// that a click never reaches, or that nothing answers, fails here. Each of
/// Home, DMs and Mentions changes what the list pane shows; the Dock menu's Mentions shows the Mentions list too.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct RailClickCompositionTests {
    /// From Home, a click on Mentions shows the Mentions list in the room list's place and marks the tab; a click on DMs
    /// shows the direct messages; a click on Home shows every conversation again, the Mentions list gone.
    @Test func everyRailTabChangesTheListOnARealClick() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 2, messages: 1)
        let window = open.window
        let rail = window.shell.rail
        let nswindow = try #require(window.window)
        let start = (tab: open.session.listView.tab, mentions: window.mentionsList != nil)
        let workspace = window.shell.listPane.wash.sidebarPalette
        let direct = SidebarPalette.directMessages(contrast: window.shell.options.options.contrast)

        // Act
        let mentionsSent = try await Self.click(try #require(rail.mentionsTile), in: nswindow, scene: open.scene)
        await open.scene.settle { window.mentionsList != nil }
        let onMentions = (
            tab: open.session.listView.tab, list: window.mentionsList.map { !$0.view.isHiddenOrHasHiddenAncestor } ?? false,
            rooms: open.session.list.view.isHidden, chosen: rail.mentionsTile?.isChosen
        )
        let mentionsPalette = window.shell.listPane.wash.sidebarPalette
        let dmsSent = try await Self.click(rail.tabTiles[1], in: nswindow, scene: open.scene)
        await open.scene.settle { !MainWindowController.awaitsRows(of: open.session) }
        let onDMs = (tab: open.session.listView.tab, mentions: window.mentionsList != nil, rooms: !open.session.list.view.isHidden)
        let directPalettes = (window.shell.listPane.wash.sidebarPalette, open.session.list.sidebarPalette)
        let homeSent = try await Self.click(rail.tabTiles[0], in: nswindow, scene: open.scene)
        await open.scene.settle { !MainWindowController.awaitsRows(of: open.session) }
        let onHome = (tab: open.session.listView.tab, mentions: window.mentionsList != nil, rooms: !open.session.list.view.isHidden)
        let homePalettes = (window.shell.listPane.wash.sidebarPalette, open.session.list.sidebarPalette)
        await open.close()

        // Assert
        #expect(start.tab == .home && !start.mentions)
        #expect(mentionsSent && dmsSent && homeSent)
        #expect(onMentions.tab == .mentions && onMentions.list && onMentions.rooms && onMentions.chosen == true)
        #expect(onDMs.tab == .directMessages && !onDMs.mentions && onDMs.rooms)
        #expect(onHome.tab == .home && !onHome.mentions && onHome.rooms)
        #expect(workspace == .workspace && mentionsPalette == .workspace)
        #expect(directPalettes.0 == direct && directPalettes.1 == direct)
        #expect(homePalettes.0 == .workspace && homePalettes.1 == .workspace)
    }

    /// Each tab's whole item is one target in the window (the owner's report 15, B-113): its word, the gap between
    /// icon and word, and the item's leading end beside the word all reach the tab's tile and hover it, for Home, DMs and
    /// Mentions alike (on develop df0911286f a click on the Home and Mentions words, and on any word's left end, did
    /// nothing, and the word gave no hover).
    @Test func everyTabsWordGapAndEndsAreItsTilesTarget() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 2, messages: 1)
        let rail = open.window.shell.rail
        let window = try #require(open.window.window)
        window.contentView?.layoutSubtreeIfNeeded()
        let labels = rail.subviews.compactMap { $0 as? NSTextField }

        // Act
        var misses: [String] = []
        for (tab, tile) in zip(RailTab.allCases, rail.tabTiles) {
            let label = try #require(labels.first { $0.stringValue == tab.label })
            let gapY = (min(tile.frame.maxY, label.frame.maxY) + max(tile.frame.minY, label.frame.minY)) / 2
            let points = [
                ("word", CGPoint(x: label.frame.midX, y: label.frame.midY)),
                ("gap", CGPoint(x: tile.frame.midX, y: gapY)),
                ("leading end", CGPoint(x: rail.bounds.minX + 3, y: label.frame.midY)),
                ("trailing end", CGPoint(x: rail.bounds.maxX - 3, y: label.frame.midY)),
            ]
            for (name, point) in points {
                let inWindow = rail.convert(point, to: nil)
                let hit = window.contentView?.hitTest(inWindow)
                let reaches = hit.map { $0 === tile || $0.isDescendant(of: tile) } ?? false
                if !reaches || !tile.receivesClick(at: inWindow) {
                    misses.append("\(tab.label) \(name) at \(point): hit \(hit.map { String(describing: type(of: $0)) } ?? "nothing")")
                }
            }
        }
        await open.close()

        // Assert
        #expect(misses.isEmpty, "\(misses)")
    }

    /// An explicit rail switch gives the mounted list the keyboard and preserves the Home selection.
    @Test func switchingRailTabsGivesTheirListTheKeyboard() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 2, messages: 1)
        await open.waitUntilOwned()
        await open.scene.settled { open.session.show(open.rooms[0], anchor: .liveEnd, thread: .main) }
        let controller = open.window
        let window = try #require(controller.window)
        let composer = try #require(controller.pane.composer?.textView)
        let list = open.session.list.table
        let rail = controller.shell.rail
        await open.scene.settle { list.selectedRow >= 0 }
        let originalSelection = list.selectedRowIndexes
        try #require(window.makeFirstResponder(composer))

        // Act
        let sentMentions = try await Self.click(try #require(rail.mentionsTile), in: window, scene: open.scene)
        let mentions = try #require(controller.mentionsList)
        let focusedMentions = window.firstResponder === mentions.keyboardTarget
        let reachedMentions = controller.regionTargets()[.list] === mentions.keyboardTarget
        let focusWhileEmpty = await open.scene.settled {
            mentions.apply([], older: .none, history: .readable, loaded: true)
            return window.firstResponder === mentions.keyboardTarget
        }
        let sentHome = try await Self.click(rail.tabTiles[0], in: window, scene: open.scene)
        let focusedHome = window.firstResponder === list
        let homeSelection = list.selectedRowIndexes
        let searchClosed = controller.searchField.driver.panel.isHidden && !controller.searchField.focused
        await open.close()

        // Assert
        #expect(sentMentions && sentHome)
        #expect(focusedMentions && reachedMentions && focusWhileEmpty && focusedHome)
        #expect(!originalSelection.isEmpty && homeSelection == originalSelection)
        #expect(searchClosed)
    }

    /// The Dock menu's Mentions for the window's account shows the Mentions list, not only the tab's mark.
    @Test func dockMenuMentionsShowsTheList() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, messages: 1)
        let window = open.window

        // Act
        window.showMentions(of: open.account.key)
        await open.scene.settle { window.mentionsList != nil }
        let shown = window.mentionsList.map { !$0.view.isHiddenOrHasHiddenAncestor } ?? false
        let tab = open.session.listView.tab
        await open.close()

        // Assert
        #expect(shown)
        #expect(tab == .mentions)
    }

    /// Clicks `view` where a mouse at its centre lands: the window's hit test from the view's centre must reach `view`
    /// (a tile covered, misplaced or outside the window fails here), then the button is pressed as a click presses it.
    /// Returns whether the hit test reached it. A mouse-down sent through `NSApp.sendEvent` or the window ends this test
    /// process with status 0 before the scene settles (seen 2026-11-13, not yet understood), so the press is the button's:
    /// its cell's highlight turned on by the setter (the press a real click's tile heard in the real window), its action
    /// sent as the tracking sends it on release, and the highlight turned off by the route AppKit's click tracking ends
    /// with (`highlight(_:withFrame:in:)`, past the setter), so a press the button never hears end stays on, as it did in
    /// the real window (row K13, 2026-11-17). `performClick` is not used: it sets and clears the highlight by routes of
    /// its own, which hid that fault.
    static func click(_ view: NSView, in window: NSWindow, scene: AppScene) async throws -> Bool {
        window.contentView?.layoutSubtreeIfNeeded()
        let centre = view.convert(CGPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
        let hit = window.contentView?.hitTest(centre)
        let reached = hit.map { $0 === view || $0.isDescendant(of: view) } ?? false
        guard reached, let button = view as? NSButton else {
            return false
        }
        await scene.settled {
            button.cell?.isHighlighted = true
            button.sendAction(button.action, to: button.target)
            button.cell?.highlight(false, withFrame: button.bounds, in: button)
        }
        return true
    }
}
