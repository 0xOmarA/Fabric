import AppKit
import FabricAPI
@testable import FabricAppRole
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
        await open.scene.settle { window.filesTab != nil }
        let tab = try #require(window.filesTab)
        tab.choose(FilesTabSegment.photosAndVideos)
        await open.scene.settle { tab.shownEntries.count == count }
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

    /// Documents: over five rows, then three scrolls of 40 pt under the resting pointer, then the pointer leaving: after
    /// every step the one row drawing a fill (`rowHover`) and showing its bar is the row under the pointer, and once the
    /// pointer has left no row draws one.
    @Test func documentRowsLightOnlyTheRowUnderThePointer() async throws {
        let (open, tab) = try await Self.filesTab(of: (0..<30).map { Self.document($0) }, count: 0)
        tab.choose(FilesTabSegment.documents)
        await open.scene.settle { tab.shownEntries.count == 30 }
        open.window.window?.layoutIfNeeded()
        tab.view.layoutSubtreeIfNeeded()
        let pointer = Pointer(tab)
        let ids = tab.shownEntries.map(\.id)
        var steps: [(String, filled: [EventId], lit: [EventId], under: [EventId])] = []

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

        let wrong = steps.filter { $0.filled != $0.under || $0.lit != $0.under }
        #expect(wrong.isEmpty, "steps where the filled or barred rows differ from the row under the pointer: \(wrong)")
        #expect(steps.allSatisfy { $0.under.count == 1 }, "\(steps)")
        #expect(Set(steps.filter { $0.0 == "scroll" }.map(\.under)).count > 1, "the scrolls brought other rows under the pointer")
        #expect(filledAfterLeaving.isEmpty)
        #expect(litAfterLeaving.isEmpty)
    }

    /// An upload must not transfer a stationary pointer's action to an adjacent file.
    @Test func newFileKeepsTheTargetOfShowInConversation() async throws {
        let (open, tab) = try await Self.filesTab(of: (0..<30).map(Self.document), count: 0)
        tab.choose(.documents)
        await open.scene.settle { tab.shownEntries.count == 30 }
        open.window.window?.layoutIfNeeded()
        let target = tab.shownEntries[3].id
        let pointer = Pointer(tab)
        let frame = try #require(tab.windowFrame(of: target))
        pointer.move(to: CGPoint(x: frame.midX, y: frame.midY))
        let button = try #require(tab.windowFrame(of: .showInConversation, on: target))
        let point = CGPoint(x: button.midX, y: button.midY)
        pointer.move(to: point)

        let upload = #"{"type":"m.room.message","event_id":"$extra:fabric.test","sender":"@alice:fabric.test","origin_server_ts":1700000990000,"content":{"msgtype":"m.file","body":"extra.pdf","url":"mxc://fabric.test/extra"}}"#
        PinsTabCompositionTests.sync([upload], in: open)
        await open.scene.settle { tab.shownEntries.count == 31 }
        open.window.window?.layoutIfNeeded()
        let under = Self.under(point, in: tab)
        let buttonAfter = tab.windowFrame(of: .showInConversation, on: target)
        let lit = tab.litItems
        await open.close()

        #expect(under == [target] && lit == [target])
        #expect(buttonAfter == button)
    }

    /// The document's two lines have the same reading measure before, during and after showing actions.
    @Test func documentTextKeepsItsWidthWhenTheActionBarAppears() async throws {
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

        pointer.move(to: CGPoint(x: frame.minX + 60, y: frame.midY))
        tab.view.layoutSubtreeIfNeeded()
        let hovered = labels.map(\.frame)
        let isHovered = tab.litItems == [id]
        pointer.leave()
        tab.view.layoutSubtreeIfNeeded()
        let released = labels.map(\.frame)
        await open.close()

        #expect(rest.count == 2 && rest.allSatisfy { $0.width > 0 })
        #expect(isHovered)
        #expect(hovered == rest && released == rest)
    }

    /// The original can be in use by the media viewer while the Files tab still draws that entry below it.
    @Test func theFilesMenuExplainsWhatIsWaitingForTheOriginal() async throws {
        let (open, tab) = try await Self.filesTab(of: [FilesTabCompositionTests.photo(1)], count: 1)
        let entry = try #require(tab.shownEntries.first)
        let endpoint = "/_matrix/client/v1/media/download/fabric.test/pic1"
        let opener = open.session.mediaOpener
        let position = try #require(tab.windowFrame(of: entry.id))
        let pointer = Pointer(tab)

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
        let open = try await OpenWindow.launch(rooms: 1, extra: FilesTabCompositionTests.media)
        try await open.showRoomWithRows(open.rooms[0])
        let window = open.window
        await open.scene.settle { window.shownFacts?.room == open.rooms[0] }
        let filesTab = try #require(window.header.tabs.first { $0.accessibilityLabel() == L10n.headerTabFiles() })
        _ = filesTab.accessibilityPerformPress()
        await open.scene.settle { window.filesTab?.shownEntries.count == 4 }
        let tab = try #require(window.filesTab)
        let photo = try #require(tab.shownEntries.first { $0.kind == .image })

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
        await open.scene.settle { !open.session.viewing.quickLookShown.isEmpty }
        let series = open.session.viewing.quickLookShown.first?.series
        await open.close()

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
    /// edge without it; the others draw no edge, as Slack's tiles.
    @Test func selectedTileDrawsTheFocusEdge() async throws {
        let (open, tab) = try await Self.filesTab()
        let ids = tab.shownEntries.map(\.id)
        let nswindow = try #require(open.window.window)

        tab.grid.selectionIndexPaths = [IndexPath(item: 1, section: 0)]
        nswindow.makeFirstResponder(tab.grid)
        let focused = tab.tileEdge(of: ids[1])
        let other = tab.tileEdge(of: ids[0])
        nswindow.makeFirstResponder(nil)
        let unfocused = tab.tileEdge(of: ids[1])
        await open.close()

        #expect(focused?.colour == FabricColor.color(.accent).cgColor)
        #expect(focused?.width == 1.5)
        #expect(unfocused?.colour == FabricColor.color(.metaText).cgColor)
        #expect(other?.width == 0)
    }
}
