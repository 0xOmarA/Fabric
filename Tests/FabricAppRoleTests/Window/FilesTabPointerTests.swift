import AppKit
import FabricAPI
import FabricAppRole
import FabricComponents
import FabricCore
import FabricPresentation
import FabricStrings
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// The Files tab's pointer behaviour in the production window (DESIGN.md 3.13.8; `channel-header/034`): one hover over
/// the grid, decided from where the pointer is and what is laid out there (`HoverTracker`), so at most one tile shows
/// its bar and it is the tile under the pointer, after moves and after scrolls under a resting pointer; the bar's
/// button under the pointer is the one lit; the pointing hand shows while the hover is on a tile; a document row draws
/// `rowHover` under the pointer alone and drops it when the pointer leaves; the selected tile draws its edge in `accent`
/// while the grid holds the focus. The tests set the tracker's pointer (its seam) and
/// recompute as its tracking area and the clip view's scrolling do, and read what the views draw.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct FilesTabPointerTests {
    /// The pointer, set as the window would report it, and the grid told as its tracking area tells it.
    @MainActor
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

    /// The Files tab of a room of `messages`, shown and laid out once it lists `count` items.
    static func filesTab(of messages: [SceneMessage]? = nil, count: Int = 40) async throws -> (OpenWindow, FilesTabViewController) {
        let open = try await OpenWindow.launch(rooms: 1, extra: messages ?? (0..<40).map { FilesTabCompositionTests.photo($0) })
        try await open.showRoomWithRows(open.rooms[0])
        let window = open.window
        await open.scene.settle { window.shownFacts?.room == open.rooms[0] }
        let filesTab = try #require(window.header.tabs.first { $0.accessibilityLabel() == L10n.headerTabFiles() })
        _ = filesTab.accessibilityPerformPress()
        await open.scene.settle { window.filesTab?.shownEntries.count == count }
        let tab = try #require(window.filesTab)
        window.window?.layoutIfNeeded()
        tab.view.layoutSubtreeIfNeeded()
        return (open, tab)
    }

    /// The document `doc<index>.pdf`, sent `100 + index` seconds after the scene's base time.
    static func document(_ index: Int) -> SceneMessage {
        FilesTabCompositionTests.message(
            "$doc\(index):fabric.test",
            #"{"msgtype":"m.file","body":"doc\#(index).pdf","url":"mxc://fabric.test/doc\#(index)","info":{"mimetype":"application/pdf","size":4321}}"#,
            at: Int64(100 + index))
    }

    /// The document rows that draw a fill, read from their layers.
    static func filled(in tab: FilesTabViewController) -> [EventId] {
        tab.shownEntries.map(\.id).filter { tab.rowFill(of: $0) != nil }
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

    /// Documents: over five rows, then three scrolls of 40 pt under the resting pointer, then the pointer leaving: after
    /// every step the one row drawing a fill (`rowHover`) and showing its bar is the row under the pointer, and once the
    /// pointer has left no row draws one.
    @Test func documentRowsLightOnlyTheRowUnderThePointer() async throws {
        // Arrange
        let (open, tab) = try await Self.filesTab(of: (0..<30).map { Self.document($0) }, count: 0)
        tab.choose(FilesTabSegment.documents)
        await open.scene.settle { tab.shownEntries.count == 30 }
        open.window.window?.layoutIfNeeded()
        tab.view.layoutSubtreeIfNeeded()
        let pointer = Pointer(tab)
        let ids = tab.shownEntries.map(\.id)
        var steps: [(String, filled: [EventId], lit: [EventId], under: [EventId])] = []

        // Act
        for id in ids.prefix(5) {
            guard let frame = tab.windowFrame(of: id) else {
                continue
            }
            let point = CGPoint(x: frame.minX + 60, y: frame.midY)
            pointer.move(to: point)
            steps.append(("move", Self.filled(in: tab), tab.litItems, Self.under(point, in: tab)))
        }
        let restFrame = try #require(tab.windowFrame(of: ids[2]))
        let resting = CGPoint(x: restFrame.minX + 60, y: restFrame.midY)
        pointer.move(to: resting)
        let scroll = try #require(tab.grid.enclosingScrollView)
        let clip = scroll.contentView
        for _ in 1...3 {
            clip.scroll(to: CGPoint(x: 0, y: clip.bounds.minY + 40))
            scroll.reflectScrolledClipView(clip)
            open.window.window?.layoutIfNeeded()
            steps.append(("scroll", Self.filled(in: tab), tab.litItems, Self.under(resting, in: tab)))
        }
        pointer.leave()
        let filledAfterLeaving = Self.filled(in: tab)
        let litAfterLeaving = tab.litItems
        await open.close()

        // Assert
        let wrong = steps.filter { $0.filled != $0.under || $0.lit != $0.under }
        #expect(wrong.isEmpty, "steps where the filled or barred rows differ from the row under the pointer: \(wrong)")
        #expect(steps.allSatisfy { $0.under.count == 1 }, "\(steps)")
        #expect(Set(steps.filter { $0.0 == "scroll" }.map(\.under)).count > 1, "the scrolls brought other rows under the pointer")
        #expect(filledAfterLeaving.isEmpty)
        #expect(litAfterLeaving.isEmpty)
    }

    /// The document's two lines have the same reading measure before, during and after showing actions.
    @Test func documentTextKeepsItsWidthWhenTheActionBarAppears() async throws {
        // Arrange
        let (open, tab) = try await Self.filesTab(of: [Self.document(1)], count: 0)
        tab.choose(.documents)
        await open.scene.settle { tab.shownEntries.count == 1 }
        tab.view.layoutSubtreeIfNeeded()
        let id = try #require(tab.shownEntries.first?.id)
        let frame = try #require(tab.windowFrame(of: id))
        let item = try #require(tab.grid.item(at: IndexPath(item: 0, section: 0)))
        let labels = item.view.subviews.compactMap { $0 as? NSTextField }
        let pointer = Pointer(tab)
        let rest = labels.map(\.frame)

        // Act
        pointer.move(to: CGPoint(x: frame.minX + 60, y: frame.midY))
        tab.view.layoutSubtreeIfNeeded()
        let hovered = labels.map(\.frame)
        let isHovered = tab.litItems == [id]
        pointer.leave()
        tab.view.layoutSubtreeIfNeeded()
        let released = labels.map(\.frame)
        await open.close()

        // Assert
        #expect(rest.count == 2 && rest.allSatisfy { $0.width > 0 })
        #expect(isHovered)
        #expect(hovered == rest && released == rest)
    }

    /// The original can be in use by the media viewer while the Files tab still draws that entry below it.
    @Test func theFilesMenuExplainsWhatIsWaitingForTheOriginal() async throws {
        // Arrange
        let (open, tab) = try await Self.filesTab(of: [FilesTabCompositionTests.photo(1)], count: 1)
        let entry = try #require(tab.shownEntries.first)
        let endpoint = "/_matrix/client/v1/media/download/fabric.test/pic1"
        let opener = open.session.mediaOpener
        let position = try #require(tab.windowFrame(of: entry.id))
        let pointer = Pointer(tab)

        // Act
        pointer.move(to: CGPoint(x: position.midX, y: position.midY))
        let fetch = Task { @MainActor in
            do throws(MediaOpenFailure) {
                try await opener.open(entry).close()
                return true
            } catch {
                return false
            }
        }
        await open.scene.settle { tab.barButton(.save, on: entry.id)?.isEnabled == false }
        let waiting = tab.mediaMenu(for: entry)
        let waitingHelp = tab.barButton(.save, on: entry.id)?.toolTip
        let promiseWhileWaiting = tab.dragPromise(at: 0)
        open.scene.transport.answer(.get, pathPrefix: endpoint, status: 200, bytes: MediaViewerWindowTests.png)
        let opened = await fetch.value
        await open.scene.settle { tab.barButton(.save, on: entry.id)?.isEnabled == true }
        let saveEnabled = tab.barButton(.save, on: entry.id)?.isEnabled
        let ready = tab.mediaMenu(for: entry)
        pointer.leave()
        await open.close()

        // Assert
        #expect(promiseWhileWaiting != nil)
        #expect(opened)
        #expect(waitingHelp == L10n.mediaViewerAvailableAfterDownload() && saveEnabled == true)
        let actions = [L10n.filesTabSave(), L10n.filesTabCopyImage(), "Share"]
        #expect(actions.allSatisfy { waiting.item(withTitle: $0)?.isEnabled == false })
        #expect(actions.allSatisfy { waiting.item(withTitle: $0)?.subtitle == L10n.mediaViewerAvailableAfterDownload() })
        #expect(actions.allSatisfy { ready.item(withTitle: $0)?.isEnabled == true })
        #expect(waiting.item(withTitle: L10n.filesTabShowInConversation())?.isEnabled == true)
    }

    /// ⋯'s menu, the item's own menu (a secondary click) and its VoiceOver actions hold the same items: for a photo
    /// Save…, Copy Image, Copy Link, Forward… (a conversation qualifies), Share and Show in Conversation, and no Open in
    /// Quick Look (a photo opens in the media viewer, DESIGN.md C71); for a document Open in Quick Look first and no Copy
    /// Image. A document's Open in Quick Look opens the tab's documents from that one.
    @Test func mediaMenuOffersCopyImageOnlyForAnImage() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, extra: FilesTabCompositionTests.media)
        try await open.showRoomWithRows(open.rooms[0])
        let window = open.window
        await open.scene.settle { window.shownFacts?.room == open.rooms[0] }
        let filesTab = try #require(window.header.tabs.first { $0.accessibilityLabel() == L10n.headerTabFiles() })
        _ = filesTab.accessibilityPerformPress()
        await open.scene.settle { window.filesTab?.shownEntries.count == 3 }
        let tab = try #require(window.filesTab)
        let photo = try #require(tab.shownEntries.first { $0.kind == .image })

        // Act
        let photoMenu = tab.mediaMenu(for: photo)
        let photoItems = photoMenu.items.map(\.title)
        let photoView = try #require(tab.itemView(of: photo.id))
        let secondaryClick = photoView.menu?.items.map(\.title)
        let voiceOver = photoView.accessibilityCustomActions()?.map(\.name)
        tab.choose(FilesTabSegment.documents)
        await open.scene.settle { window.filesTab?.shownEntries.count == 1 }
        let document = try #require(tab.shownEntries.first)
        let documentMenu = tab.mediaMenu(for: document)
        let documentItems = documentMenu.items.map(\.title)
        let quickLook = try #require(documentMenu.items.first)
        tab.mediaMenuChosen(quickLook)
        await open.scene.settle { !window.statistics.quickLookSeries.isEmpty }
        let series = window.statistics.quickLookSeries.first
        await open.close()

        // Assert
        let every = [
            L10n.filesTabOpenInQuickLook(), L10n.filesTabSave(), L10n.filesTabCopyImage(), L10n.actionCopyLink(), L10n.actionsMenuForward(),
            L10n.filesTabShowInConversation(),
        ]
        let menu = Array(every.dropLast()) + [StandInSharing.title, L10n.filesTabShowInConversation()]
        let photoMenuItems = menu.filter { $0 != L10n.filesTabOpenInQuickLook() }
        #expect(photoItems == photoMenuItems)
        #expect(secondaryClick == photoMenuItems)
        #expect(voiceOver == every.filter { $0 != L10n.filesTabOpenInQuickLook() })
        #expect(documentItems == menu.filter { $0 != L10n.filesTabCopyImage() })
        #expect(series?.entries.map(\.id.rawValue) == ["$report:fabric.test"])
        #expect(series?.index == 0)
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
