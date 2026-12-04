import AppKit
import FabricAPI
import FabricAppRole
import FabricComponents
import FabricCore
import FabricCrypto
import FabricMedia
import FabricPresentation
import FabricStrings
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// What a Files tab item's actions do in the production window (DESIGN.md 3.13.8, 3.26.3; `channel-header/034`): Save…
/// writes the decrypted original where the save panel's stand-in chose and leaves no decrypted copy behind; Copy Link
/// and Copy Image fill the window's pasteboard (a test's own); Forward… asks for a conversation; each is reached from the
/// bar, the menu and VoiceOver's actions. The keyboard reaches the bar: the grid's selected item shows it while the grid
/// holds the focus, Tab walks its buttons, and the arrow keys move the selection and the bar with it. The header's four
/// tabs keep their one stop with Files chosen, ← → reach the others, and Tab goes on into the Files tab's own controls.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct FilesTabActionsTests {
    /// The original the peer sent, which only a decrypted copy holds.
    static let original = Data("the plan only the room may read \(UUID().uuidString)\n".utf8)

    /// A pasteboard of the test's own, empty.
    static func pasteboard() -> NSPasteboard {
        let board = NSPasteboard(name: NSPasteboard.Name("fabric.files-tab-actions.\(UUID().uuidString)"))
        board.clearContents()
        return board
    }

    /// An 8 × 6 PNG's bytes.
    static func png() throws -> [UInt8] {
        [UInt8](try #require(RoomPhotoCompositionTests.pngBytes))
    }

    /// Every bar button under `view`.
    static func barButtons(in view: NSView) -> [(button: IconButton, action: FilesItemAction)] {
        ((view as? FilesItemBar).map { Array(zip($0.buttons, $0.actions)) } ?? []) + view.subviews.flatMap { barButtons(in: $0) }
    }

    /// Shows the Files tab of the window's first room and waits until it lists `count` items.
    static func showFilesTab(in open: OpenWindow, count: Int) async throws -> FilesTabViewController {
        try await open.showRoomWithRows(open.rooms[0])
        let window = open.window
        await open.scene.settle { window.shownFacts?.room == open.rooms[0] }
        let filesTab = try #require(window.header.tabs.first { $0.accessibilityLabel() == L10n.headerTabFiles() })
        _ = filesTab.accessibilityPerformPress()
        await open.scene.settle { window.filesTab?.shownEntries.count == count }
        let tab = try #require(window.filesTab)
        window.window?.layoutIfNeeded()
        tab.view.layoutSubtreeIfNeeded()
        return tab
    }

    /// The encrypted document `plan.txt` holding `original`, and the ciphertext the server serves for it.
    static func encryptedPlan() throws -> (SceneMessage, [UInt8]) {
        var sink = MemoryAttachmentSink()
        let encryption = try AttachmentCipher.encrypt(source: MemoryByteSource(data: original), into: &sink)
        let file =
            #"{"url":"mxc://fabric.test/plan","key":{"kty":"oct","key_ops":["encrypt","decrypt"],"alg":"A256CTR","k":"\#(encryption.key.revealJWKKey())","ext":true},"iv":"\#(encryption.ivBase64)","hashes":{"sha256":"\#(encryption.sha256Base64)"},"v":"v2"}"#
        let message = FilesTabCompositionTests.message(
            "$plan:fabric.test", #"{"msgtype":"m.file","body":"plan.txt","file":\#(file),"info":{"mimetype":"text/plain","size":\#(original.count)}}"#,
            at: 300)
        return (message, sink.bytes)
    }

    /// The document `deck.pdf`, which carries its own thumbnail of `size` bytes.
    static func deck(thumbnailSize size: Int) -> SceneMessage {
        FilesTabCompositionTests.message(
            "$deck:fabric.test",
            #"{"msgtype":"m.file","body":"deck.pdf","url":"mxc://fabric.test/deck","info":{"mimetype":"application/pdf","size":99999,"thumbnail_url":"mxc://fabric.test/deckthumb","thumbnail_info":{"mimetype":"image/png","w":8,"h":6,"size":\#(size)}}}"#,
            at: 300)
    }

    /// The files of `area`'s folder holding the original's bytes.
    static func copies(in area: TemporaryPlaintextArea) -> [URL] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: area.directory.path(percentEncoded: false))) ?? []
        return names.map { area.directory.appending(path: $0, directoryHint: .notDirectory) }.filter { (try? Data(contentsOf: $0)) == original }
    }

    /// The VoiceOver action named `name` of the item view of `id`, performed; whether it was there.
    static func perform(_ name: String, on id: EventId, in tab: FilesTabViewController) -> Bool {
        guard let action = tab.itemView(of: id)?.accessibilityCustomActions()?.first(where: { $0.name == name }) else {
            return false
        }
        return action.handler?() == true
    }

    /// An encrypted room's document: Save… on its bar asks the save panel's stand-in, which chooses the scene's export
    /// file, and that file then holds the decrypted original; the account's temporary area holds no decrypted copy once
    /// the save ended, and the server was asked for the ciphertext only.
    @Test func saveWritesTheDecryptedOriginalWhereThePanelChoseAndKeepsNoCopy() async throws {
        // Arrange
        let (message, ciphertext) = try Self.encryptedPlan()
        let open = try await OpenWindow.launch(rooms: 1, extra: [message]) { scene, _ in
            scene.transport.answer(.get, pathPrefix: "/_matrix/client/v1/media/download/fabric.test/plan", status: 200, bytes: ciphertext)
            scene.transport.answer(.get, pathPrefix: "/_matrix/media/v3/download/fabric.test/plan", status: 200, bytes: ciphertext)
        }
        let tab = try await Self.showFilesTab(in: open, count: 0)
        tab.choose(FilesTabSegment.documents)
        await open.scene.settle { tab.shownEntries.count == 1 }
        open.window.window?.layoutIfNeeded()
        tab.view.layoutSubtreeIfNeeded()
        let id = try EventId("$plan:fabric.test")
        let frame = try #require(tab.windowFrame(of: id))
        tab.hover.pointerSource = { CGPoint(x: frame.midX, y: frame.midY) }
        tab.hover.recompute(.move)
        let area = open.session.surface.media.temporary

        // Act
        let save = try #require(tab.barButton(.save, on: id))
        save.performClick(nil)
        await open.scene.settle { open.window.statistics.mediaSaved == 1 }
        let saved = try? Data(contentsOf: open.scene.exportFile)
        await open.scene.settle { Self.copies(in: area).isEmpty }
        let copiesAfter = Self.copies(in: area)
        let downloads = open.scene.transport.paths.filter { $0.contains("/download/fabric.test/plan") }
        await open.close()

        // Assert
        #expect(saved == Self.original)
        #expect(copiesAfter.isEmpty)
        #expect(downloads.count == 1)
    }

    /// A photo's VoiceOver actions do what the menu's items do: Copy Link puts the message's matrix.to link on the
    /// window's pasteboard, Copy Image the picture the server serves, Forward… offers the conversations to send it to,
    /// Show in Conversation goes back to the Messages tab, and Save… asks the save panel's stand-in. Copy Image is offered
    /// once the picture's file is in (C-260).
    @Test func voiceOverActionsCopyForwardShowAndSave() async throws {
        // Arrange
        let png = try Self.png()
        let open = try await OpenWindow.launch(rooms: 2, extra: FilesTabCompositionTests.media) { scene, _ in
            scene.transport.answer(.get, pathPrefix: "/_matrix/client/v1/media/download/fabric.test/beach", status: 200, bytes: png)
            scene.transport.answer(.get, pathPrefix: "/_matrix/media/v3/download/fabric.test/beach", status: 200, bytes: png)
        }
        let tab = try await Self.showFilesTab(in: open, count: 3)
        let board = Self.pasteboard()
        defer { board.releaseGlobally() }
        open.window.pane.pasteboard = board
        let prompts = open.scene.prompts
        let beach = try EventId("$beach:fabric.test")

        // Act
        let linked = Self.perform(L10n.actionCopyLink(), on: beach, in: tab)
        await open.scene.settle { board.string(forType: .string) != nil }
        let link = board.string(forType: .string)
        board.clearContents()
        await open.scene.settle { tab.itemView(of: beach)?.accessibilityCustomActions()?.contains { $0.name == L10n.filesTabCopyImage() } == true }
        let copied = Self.perform(L10n.filesTabCopyImage(), on: beach, in: tab)
        await open.scene.settle { board.canReadObject(forClasses: [NSImage.self]) }
        let image = board.readObjects(forClasses: [NSImage.self])?.first as? NSImage
        let forwarded = Self.perform(L10n.actionsMenuForward(), on: beach, in: tab)
        await open.scene.settle { prompts.conversationChoices.count == 1 }
        let choices = prompts.conversationChoices.first?.map { $0.room }
        let saved = Self.perform(L10n.filesTabSave(), on: beach, in: tab)
        await open.scene.settle { open.window.statistics.mediaSaved == 1 }
        let savedBytes = try? Data(contentsOf: open.scene.exportFile)
        let shown = Self.perform(L10n.filesTabShowInConversation(), on: beach, in: tab)
        await open.scene.settle { open.window.pane.tabContent == nil }
        let tabAfter = open.window.shownTab
        await open.close()

        // Assert
        #expect(linked && link?.hasPrefix("https://matrix.to/#/") == true && link?.contains("$beach:fabric.test") == true, "\(link ?? "nil")")
        #expect(copied && image?.size == NSSize(width: 8, height: 6))
        #expect(forwarded && choices?.contains(open.rooms[1]) == true, "\(choices ?? [])")
        #expect(saved && savedBytes == Data(png))
        #expect(shown && tabAfter == .messages)
    }

    /// With Keyboard Navigation on, the grid holding the focus shows the bar on its selected tile only; Tab walks the
    /// bar's buttons (Save…, Forward…, Show in Conversation, ⋯) with the bar staying shown, and the Tab after its last
    /// button leaves the grid and the bar hides. → moves the selection to the next tile and the bar with it.
    /// The photos' files are served, so Save… is not waiting for an original (C-260) and takes its stop.
    /// Each small photo's tile downloads the file itself, and the shown bar's Save… waits for it (C-260). The pointer is
    /// away from the grid, as a keyboard user's is; the real pointer, which other work on the Mac moves, never decides.
    /// The grid starts without the focus: the tab can hand it the focus when it opens, and taking it again changes
    /// nothing, so the test would not see the grid gain it.
    @Test func keyboardShowsTheSelectedTilesBarAndTabWalksItsButtons() async throws {
        // Arrange
        let png = try Self.png()
        let open = try await OpenWindow.launch(rooms: 2, extra: (0..<6).map(FilesTabCompositionTests.photo)) { scene, _ in
            for path in ["/_matrix/client/v1/media/", "/_matrix/media/v3/"] {
                scene.transport.answer(.get, pathPrefix: path + "download/fabric.test/pic", status: 200, bytes: png)
                scene.transport.answer(.get, pathPrefix: path + "thumbnail/fabric.test/pic", status: 200, bytes: png)
            }
        }
        let tab = try await Self.showFilesTab(in: open, count: 6)
        tab.hover.pointerSource = { CGPoint(x: -1_000, y: -1_000) }
        let window = try #require(open.window.window as? ShellWindow)
        window.keyboardNavigation = { true }
        let ids = tab.shownEntries.map(\.id)
        let tabKey = try #require(WindowFocusOrderTests.tab(backward: false, in: window))
        let right = try #require(WindowFocusOrderTests.key(.rightArrow, in: window))
        window.makeFirstResponder(nil)
        tab.grid.selectionIndexPaths = [IndexPath(item: 0, section: 0)]

        // Act
        let beforeFocus = tab.litItems
        let selectedBeforeFocus = tab.grid.selectionIndexPaths.map(\.item)
        let tookFocus = window.makeFirstResponder(tab.grid)
        await open.scene.settle { tab.litItems == [ids[0]] }
        let onFocus = tab.litItems
        let focusedOn = "\(tookFocus) \(window.firstResponder.map { "\(type(of: $0))" } ?? "nil") \(open.window.paneCurtainShows)"
            + " \(tab.grid.visibleItems().count) tiles realized, selection \(tab.grid.selectionIndexPaths.map(\.item)) (before focus \(selectedBeforeFocus)), grid \(tab.grid.frame.size)"
        window.sendEvent(right)
        await open.scene.settle { tab.litItems == [ids[1]] }
        let afterArrow = (tab.grid.selectionIndexPaths.first?.item, tab.litItems)
        await open.scene.settle {
            let shown = Self.barButtons(in: tab.view).filter { $0.action == .save && !$0.button.isHiddenOrHasHiddenAncestor }
            return !shown.isEmpty && shown.allSatisfy(\.button.isEnabled)
        }
        let barStates = Self.barButtons(in: tab.view).map {
            "\(String(describing: $0.action)) \($0.button.isEnabled) \($0.button.isHidden) \($0.button.toolTip ?? "")"
        }
        var walked: [FilesItemAction?] = []
        var shownWhileWalking: [[EventId]] = []
        var responders: [String] = []
        for _ in 0..<4 {
            window.sendEvent(tabKey)
            await open.scene.settle { tab.litItems == [ids[1]] }
            walked.append(Self.barButtons(in: tab.view).first { $0.button === window.firstResponder }?.action)
            responders.append(window.firstResponder.map { "\(type(of: $0))" } ?? "nil")
            shownWhileWalking.append(tab.litItems)
        }
        window.sendEvent(tabKey)
        await open.scene.settle { tab.litItems.isEmpty }
        let leftFor = window.firstResponder.map { "\(type(of: $0))" }
        let afterLeaving = tab.litItems
        await open.close()

        // Assert
        #expect(beforeFocus.isEmpty)
        #expect(onFocus == [ids[0]], "\(focusedOn)")
        #expect(afterArrow.0 == 1 && afterArrow.1 == [ids[1]])
        #expect(walked == [.save, .forward, .showInConversation, .more], "\(responders) \(barStates)")
        #expect(shownWhileWalking == Array(repeating: [ids[1]], count: 4))
        #expect(afterLeaving.isEmpty, "focus went to \(leftFor ?? "nothing")")
        #expect(!Self.barButtons(in: tab.view).contains { $0.button === window.firstResponder })
    }

    /// With Files chosen, the header's four tabs are still one stop: Tab from the chosen Files tab goes next to the
    /// Files tab's switch, then its filter button, then the grid; ← from Files reaches Pins, and → comes back to Files.
    @Test func filesIsTheHeadersFourthTabAndTabGoesOnIntoItsControls() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, extra: FilesTabCompositionTests.media)
        let tab = try await Self.showFilesTab(in: open, count: 3)
        let window = try #require(open.window.window as? ShellWindow)
        window.keyboardNavigation = { true }
        let header = open.window.header
        let shownTabs = header.tabs.filter { !$0.isHidden }.compactMap { $0 as? HeaderTabButton }.sorted { $0.frame.minX < $1.frame.minX }
        let files = try #require(shownTabs.first { $0.isChosenTab })
        let tabKey = try #require(WindowFocusOrderTests.tab(backward: false, in: window))
        let left = try #require(WindowFocusOrderTests.key(.leftArrow, in: window))
        let right = try #require(WindowFocusOrderTests.key(.rightArrow, in: window))

        // Act
        let labels = shownTabs.map { $0.accessibilityLabel() ?? "" }
        window.makeFirstResponder(files)
        var after: [NSResponder?] = []
        for _ in 0..<3 {
            window.sendEvent(tabKey)
            after.append(window.firstResponder)
        }
        window.makeFirstResponder(files)
        window.sendEvent(left)
        let leftOfFiles = (window.firstResponder as? HeaderTabButton)?.accessibilityLabel()
        window.sendEvent(right)
        let backOnFiles = window.firstResponder === files
        await open.close()

        // Assert
        #expect(labels == [L10n.headerTabMessages(), L10n.headerTabThreads(), L10n.headerTabPins(), L10n.headerTabFiles()])
        #expect(files.accessibilityLabel() == L10n.headerTabFiles())
        #expect(after.count == 3 && after[0] === tab.segments && after[1] === tab.filterButton && after[2] === tab.grid, "\(after.map { $0.map { "\(type(of: $0))" } ?? "nil" })")
        #expect(leftOfFiles == L10n.headerTabPins())
        #expect(backOnFiles)
    }

    /// A document row draws the message's own thumbnail where the message carries one, fetched as a thumbnail, and the
    /// document glyph where it carries none, without downloading the file to draw its row.
    @Test func documentRowDrawsTheMessagesThumbnailOrTheGlyph() async throws {
        // Arrange
        let png = try Self.png()
        let withThumbnail = Self.deck(thumbnailSize: png.count)
        let open = try await OpenWindow.launch(rooms: 1, extra: [withThumbnail, FilesTabCompositionTests.media[2]]) { scene, _ in
            for prefix in ["/_matrix/client/v1/media/", "/_matrix/media/v3/"] {
                for kind in ["download", "thumbnail"] {
                    scene.transport.answer(.get, pathPrefix: "\(prefix)\(kind)/fabric.test/deckthumb", status: 200, bytes: png)
                }
            }
        }
        let tab = try await Self.showFilesTab(in: open, count: 0)
        tab.choose(FilesTabSegment.documents)
        await open.scene.settle { tab.shownEntries.count == 2 }
        open.window.window?.layoutIfNeeded()
        let deck = try EventId("$deck:fabric.test")
        let report = try EventId("$report:fabric.test")

        // Act
        await open.scene.settle { tab.drawsThumbnail(deck) == true }
        let deckDraws = tab.drawsThumbnail(deck)
        let reportDraws = tab.drawsThumbnail(report)
        let fileDownloads = open.scene.transport.paths.filter { $0.contains("fabric.test/deck?") || $0.hasSuffix("fabric.test/deck") || $0.contains("fabric.test/report") }
        await open.close()

        // Assert
        #expect(deckDraws == true)
        #expect(reportDraws == false)
        #expect(fileDownloads.isEmpty, "\(fileDownloads)")
    }
}
