import AppKit
import FabricAppRole
import FabricCore
import FabricStrings
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// The Files tab's pointer behaviour in the production window (DESIGN.md 3.13.8; `channel-header/034`): one hover over
/// the grid, decided from where the pointer is and what is laid out there (`HoverTracker`), so at most one tile shows
/// its bar and it is the tile under the pointer, after moves and after scrolls under a resting pointer; the bar's
/// button under the pointer is the one lit; the pointing hand shows while the hover is on a tile; the selected tile
/// draws its edge in `accent` while the grid holds the focus. The tests set the tracker's pointer (its seam) and
/// recompute as its tracking area and the clip view's scrolling do, and read what the views draw.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct FilesTabPointerTests {
    /// The pointer, set as the window would report it, and the grid told as its tracking area tells it.
    final class Pointer {
        var location: CGPoint?
        let tab: FilesTabViewController
        var shapes: [String] = []

        init(_ tab: FilesTabViewController) {
            self.tab = tab
            tab.hover.pointerSource = { [unowned self] in self.location }
            tab.pointerCursor.show = { [unowned self] shape in self.shapes.append("\(shape)") }
        }

        func move(to point: CGPoint) {
            location = point
            tab.hover.recompute(.move)
        }

        func leave() {
            location = nil
            tab.hover.recompute(.exit)
        }
    }

    /// The Files tab of a room of 40 photos, shown and laid out.
    static func filesTab() async throws -> (OpenWindow, FilesTabViewController) {
        let open = try await OpenWindow.launch(rooms: 1, extra: (0..<40).map(FilesTabCompositionTests.photo))
        try await open.showRoomWithRows(open.rooms[0])
        let window = open.window
        await open.scene.settle { window.header.content?.conversation == open.rooms[0].rawValue }
        let filesTab = try #require(window.header.tabs.first { $0.accessibilityLabel() == L10n.headerTabFiles() })
        _ = filesTab.accessibilityPerformPress()
        await open.scene.settle { window.filesTab?.shownEntries.count == 40 }
        let tab = try #require(window.filesTab)
        window.window?.layoutIfNeeded()
        tab.view.layoutSubtreeIfNeeded()
        return (open, tab)
    }

    /// The tile the layout puts under `point` (window coordinates), if any.
    static func under(_ point: CGPoint, in tab: FilesTabViewController) -> [EventId] {
        tab.shownEntries.map(\.id).filter { tab.windowFrame(of: $0)?.contains(point) == true }
    }

    /// Over six tiles, then five scrolls of 53 pt under the resting pointer, then the pointer leaving: after every step
    /// at most one tile shows its bar, and it is the one under the pointer; the hand shows while on a tile and the arrow
    /// comes back when the pointer leaves; a move inside one tile changes no item's look and a move to the next changes
    /// two (the one left and the one entered).
    @Test func oneTileShowsItsBarAndItIsTheOneUnderThePointer() async throws {
        // Arrange
        let (open, tab) = try await Self.filesTab()
        let pointer = Pointer(tab)
        let ids = tab.shownEntries.map(\.id)
        var steps: [(String, lit: [EventId], under: [EventId])] = []

        // Act
        for id in ids.prefix(6) {
            guard let frame = tab.windowFrame(of: id) else {
                continue
            }
            let point = CGPoint(x: frame.midX, y: frame.midY + 20)
            pointer.move(to: point)
            steps.append(("move", tab.litItems, Self.under(point, in: tab)))
        }
        let restFrame = try #require(tab.windowFrame(of: ids[1]))
        let resting = CGPoint(x: restFrame.midX, y: restFrame.midY + 20)
        pointer.move(to: resting)
        let beforeInside = tab.lookChanges
        pointer.move(to: CGPoint(x: resting.x + 3, y: resting.y + 3))
        let insideChanges = tab.lookChanges - beforeInside
        let nextFrame = try #require(tab.windowFrame(of: ids[2]))
        let beforeNext = tab.lookChanges
        pointer.move(to: CGPoint(x: nextFrame.midX, y: nextFrame.midY + 20))
        let nextChanges = tab.lookChanges - beforeNext
        pointer.move(to: resting)
        let handWhileOn = pointer.shapes.last
        let scroll = try #require(tab.grid.enclosingScrollView)
        let clip = scroll.contentView
        for _ in 1...5 {
            clip.scroll(to: CGPoint(x: 0, y: clip.bounds.minY + 53))
            scroll.reflectScrolledClipView(clip)
            open.window.window?.layoutIfNeeded()
            steps.append(("scroll", tab.litItems, Self.under(resting, in: tab)))
        }
        pointer.leave()
        let afterLeaving = tab.litItems
        let shapeAfterLeaving = pointer.shapes.last
        await open.close()

        // Assert
        let wrong = steps.filter { $0.lit != $0.under }
        #expect(wrong.isEmpty, "steps where the tiles showing a bar differ from the tile under the pointer: \(wrong)")
        #expect(Set(steps.filter { $0.0 == "scroll" }.map(\.under)).count > 1, "the scrolls brought other tiles under the pointer")
        #expect(afterLeaving.isEmpty)
        #expect(insideChanges == 0)
        #expect(nextChanges == 2)
        #expect(handWhileOn == "pointingHand")
        #expect(shapeAfterLeaving == "arrow")
    }

    /// On a tile's bar, the button under the pointer is the one drawn lit, and no other; leaving the bar for the tile
    /// unlights it. The bar holds Save…, Forward… (a conversation qualifies), Show in Conversation and ⋯; each button is
    /// named for VoiceOver and enabled. Show in Conversation shows the Messages tab again.
    @Test func barButtonUnderThePointerIsLitAndShowInConversationGoesBackToTheMessages() async throws {
        // Arrange
        let (open, tab) = try await Self.filesTab()
        let pointer = Pointer(tab)
        let id = try #require(tab.shownEntries.first?.id)
        let frame = try #require(tab.windowFrame(of: id))
        pointer.move(to: CGPoint(x: frame.midX, y: frame.midY + 20))
        tab.view.layoutSubtreeIfNeeded()
        var lit: [FilesItemAction?] = []

        // Act
        let actions = tab.shownActions(on: id)
        for action in actions {
            let button = try #require(tab.windowFrame(of: action, on: id))
            pointer.move(to: CGPoint(x: button.midX, y: button.midY))
            lit.append(tab.litAction(on: id))
        }
        pointer.move(to: CGPoint(x: frame.midX, y: frame.maxY - 10))
        let afterLeavingBar = tab.litAction(on: id)
        let names = actions.compactMap { tab.barButton($0, on: id)?.cell?.accessibilityLabel() }
        let enabled = actions.allSatisfy { tab.barButton($0, on: id)?.isEnabled == true }
        tab.barButton(.showInConversation, on: id)?.performClick(nil)
        await open.scene.settle { open.window.pane.tabContent == nil }
        let shownTab = open.window.shownTab
        await open.close()

        // Assert
        #expect(actions == [.save, .forward, .showInConversation, .more])
        #expect(lit == actions.map(Optional.some))
        #expect(afterLeavingBar == nil)
        #expect(names == [L10n.filesTabSave(), L10n.actionsMenuForward(), L10n.filesTabShowInConversation(), L10n.actionsMoreActions()])
        #expect(enabled)
        #expect(shownTab == .messages)
    }

    /// ⋯'s media menu holds Save…, Copy Image and Open in Quick Look for a photo, and no Copy Image for a document; Open
    /// in Quick Look opens the tab's items from that one.
    @Test func mediaMenuOffersCopyImageOnlyForAnImage() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, extra: FilesTabCompositionTests.media)
        try await open.showRoomWithRows(open.rooms[0])
        let window = open.window
        await open.scene.settle { window.header.content?.conversation == open.rooms[0].rawValue }
        let filesTab = try #require(window.header.tabs.first { $0.accessibilityLabel() == L10n.headerTabFiles() })
        _ = filesTab.accessibilityPerformPress()
        await open.scene.settle { window.filesTab?.shownEntries.count == 3 }
        let tab = try #require(window.filesTab)
        let photo = try #require(tab.shownEntries.first { $0.kind == .image })

        // Act
        let photoMenu = tab.mediaMenu(for: photo)
        let photoItems = photoMenu.items.map(\.title)
        let quickLook = try #require(photoMenu.items.last)
        tab.mediaMenuChosen(quickLook)
        await open.scene.settle { !window.statistics.quickLookSeries.isEmpty }
        let series = window.statistics.quickLookSeries.first
        tab.choose(FilesTabSegment.documents)
        await open.scene.settle { window.filesTab?.shownEntries.count == 1 }
        let document = try #require(tab.shownEntries.first)
        let documentItems = tab.mediaMenu(for: document).items.map(\.title)
        await open.close()

        // Assert
        #expect(photoItems == [L10n.filesTabSave(), L10n.filesTabCopyImage(), L10n.filesTabOpenInQuickLook()])
        #expect(documentItems == [L10n.filesTabSave(), L10n.filesTabOpenInQuickLook()])
        #expect(series?.entries.map(\.id.rawValue) == ["$clip:fabric.test", "$dune:fabric.test", "$beach:fabric.test"])
        #expect(series.map { $0.entries[$0.index].id } == photo.id)
    }

    /// The selected tile draws a 1.5 pt `accent` edge while the grid holds the keyboard focus and a 1.5 pt `metaText`
    /// edge without it; the others keep their 1 pt `hairline` edge.
    @Test func selectedTileDrawsTheFocusEdge() async throws {
        // Arrange
        let (open, tab) = try await Self.filesTab()
        let ids = tab.shownEntries.map(\.id)
        let nswindow = try #require(open.window.window)

        // Act
        tab.grid.selectionIndexPaths = [IndexPath(item: 1, section: 0)]
        nswindow.makeFirstResponder(tab.grid)
        let focused = tab.tileEdge(of: ids[1])
        let other = tab.tileEdge(of: ids[0])
        nswindow.makeFirstResponder(nil)
        let unfocused = tab.tileEdge(of: ids[1])
        await open.close()

        // Assert
        #expect(focused?.colour == FabricColor.color(.accent).cgColor)
        #expect(focused?.width == 1.5)
        #expect(unfocused?.colour == FabricColor.color(.metaText).cgColor)
        #expect(other?.colour == FabricColor.color(.hairline).cgColor)
        #expect(other?.width == 1)
    }
}
