import AppKit
import FabricComponents
import FabricCore
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestTime
import FabricUI
import Testing

/// What a keystroke costs the composer's surface on the main actor (ES-B5's surface half, DESIGN.md 3.11.14), where its
/// chips' pictures are read (3.11.8), and the window key state Send starts from (3.11.7).
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ComposerSurfaceWorkTests {
    @Test func aShortCardMakesRoomForTextAndReviewingEveryAttachment() throws {
        let root = try TestScratch.newFolder(named: "files")
        let fixture = ComposerControllerFixture()
        let window = ComposerSurfaceBehaviourTests.window()
        defer { window.close() }
        fixture.controller.window = window
        let surface = ComposerSurfaceTests.surface(fixture, width: 400)
        window.contentView?.addSubview(surface)
        let message = String(repeating: "Check the captions before Friday. ", count: 16)
        fixture.type(message)
        fixture.controller.attach((1...4).map { .file(root.appending(path: "Notes \($0).txt")) })
        func layout(height: CGFloat) {
            surface.frame.size.height = surface.accessoryHeight(cardHeight: height)
            surface.layoutSubtreeIfNeeded()
        }
        layout(height: 231)
        let editor = fixture.controller.textView
        let clip = try #require(editor.enclosingScrollView)
        let first = try #require(surface.chips.first)
        let files = try #require(first.enclosingScrollView)
        #expect(surface.frame.height <= 231)
        #expect(clip.contentSize.height >= ComposerLayout.lineHeight)
        #expect(surface.bounds.contains(clip.convert(clip.bounds, to: surface)))
        #expect(files.contentSize.height >= first.bounds.height && files.contentSize.height < 2 * first.bounds.height)
        let last = try #require(surface.chips.last)
        last.scrollToVisible(last.bounds)
        #expect(last.visibleRect.contains(last.bounds))
        layout(height: 700)
        #expect(files.contentSize.height >= 2 * first.bounds.height)
        #expect(editor.string == message && fixture.controller.attachments.count == 4)
    }

    @Test func identicalFilenamesShowOnlyTheNecessaryFoldersInTheComposer() throws {
        let root = try TestScratch.newFolder(named: "unrelated-private-parent")
        let first = root.appending(path: "Earlier/Export/Invoice.txt")
        let approved = root.appending(path: "Approved/Export/Invoice.txt")
        let fixture = ComposerControllerFixture()
        let surface = ComposerSurfaceTests.surface(fixture)
        fixture.controller.attach([.file(first)])
        #expect(surface.chips.first?.detail.stringValue == "Plain Text")
        fixture.controller.attach([.file(approved)])
        let rows = surface.chips
        #expect(rows.map(\.content.name) == ["Invoice.txt", "Invoice.txt"])
        #expect(rows.map { $0.detail.stringValue } == ["Earlier / Export · Plain Text", "Approved / Export · Plain Text"])
        let kept = try #require(rows.last)
        fixture.controller.removeAttachment(at: 0)
        #expect(surface.chips.first === kept)
        #expect(kept.accessibilityLabel()?.contains("Approved / Export") == true)
        #expect(kept.accessibilityLabel()?.contains("private-parent") == false)
        #expect(kept.remove.accessibilityLabel()?.contains("Approved") == true)
        #expect(fixture.controller.attachments == [.file(approved)])
    }

    @Test func replacingAnAttachmentKeepsTheWholeDraftUntilTheFileIsChosenAgain() async throws {
        let folder = try TestScratch.newFolder(named: "file-change")
        let invoice = folder.appending(path: "Invoice.txt")
        try Data("first".utf8).write(to: invoice)
        let original = ComposerAttachment.file(invoice)
        let other = ComposerAttachment.file(try Self.photo(side: 30))
        let fixture = ComposerControllerFixture()
        let surface = ComposerSurfaceTests.surface(fixture)
        let editor = fixture.controller
        fixture.type("Review both files")
        editor.attach([other, original])
        try Data("later".utf8).write(to: invoice, options: .atomic)
        fixture.pressReturn()
        fixture.pressReturn()
        await editor.sendsSettled()

        #expect(fixture.sender.sent.isEmpty && fixture.host.sentAttachments.isEmpty)
        #expect(editor.textView.string == "Review both files")
        #expect(editor.attachments == [other, .changed("Invoice.txt")])
        #expect(surface.chips.last?.attachment.needsFile == true)
        let replacement = ComposerAttachment.file(invoice)
        #expect(replacement != original)
        editor.attach([replacement])
        #expect(editor.attachments == [other, replacement])
        #expect(fixture.host.sentAttachments.isEmpty)
    }

    /// A soft-wrapped word can be edited one character at a time, then removed without hiding the original line.
    @Test func deletingTheWrappedWordRestoresTheWholeFirstLine() throws {
        let fixture = ComposerControllerFixture()
        let surface = ComposerSurfaceTests.surface(fixture, width: 320)
        surface.heightChanged = { ComposerSurfaceTests.lay(surface) }
        let editor = fixture.controller.textView
        let clip = try #require(editor.enclosingScrollView?.contentView)
        let initial = clip.bounds.height
        var prefix = ""
        let word = " review"

        for _ in 0..<20 {
            for character in word { fixture.type(String(character)) }
            ComposerSurfaceTests.lay(surface)
            if clip.bounds.height > initial { break }
            prefix = editor.string
        }
        #expect(clip.bounds.height > initial)
        for _ in word { editor.deleteBackward(nil) }
        ComposerSurfaceTests.lay(surface)

        #expect(editor.string == prefix)
        #expect(clip.bounds.height == initial)
        #expect(clip.bounds.origin == .zero)
        #expect(editor.frame.height == initial)
        let caret = try #require(editor.caretRect())
        #expect(caret.minY >= 0 && caret.maxY <= clip.bounds.maxY)
    }

    /// Typing 400 characters into a surface bound in a window, whose host lays the card out again whenever the surface
    /// asks (as the room pane does), from one line through the wrap and on over several lines, then with a
    /// file chip waiting: each keystroke lays the draft out at most once, asks the host for a layout only when the glass's
    /// height changed, reads no chip's file and asks TextKit for no caret geometry. The chip's file is read once, when the
    /// chip is made.
    @Test func keystrokeMeasuresTheDraftOnceAndReadsNoChipFile() {
        let fixture = ComposerControllerFixture()
        let window = ComposerSurfaceBehaviourTests.window()
        // Exercise several full-line growth steps at the app's minimum window height.
        window.setContentSize(NSSize(width: 900, height: 480))
        fixture.controller.window = window
        let surface = ComposerSurfaceTests.surface(fixture)
        window.contentView?.addSubview(surface)
        let reads = FileSizeReads()
        surface.fileSize = { _ in
            reads.count += 1
            return 2_400_000
        }
        surface.thumbnail = { _ in nil }
        surface.heightChanged = { ComposerSurfaceTests.lay(surface) }
        let text = String(String(repeating: "lorem ipsum dolor sit amet ", count: 15).prefix(400))
        let view = fixture.controller.textView
        var keystrokes: [KeystrokeSurfaceWork] = []

        for (index, character) in text.enumerated() {
            if index == 350 {
                fixture.controller.attach([.file(URL(fileURLWithPath: "/Volumes/Design/spec.pdf"))])
                ComposerSurfaceTests.lay(surface)
            }
            let before = (work: surface.statistics, height: surface.glassContainer.frame.height, reads: reads.count, carets: view.statistics.layoutPasses)
            fixture.type(String(character))
            surface.layoutSubtreeIfNeeded()
            keystrokes.append(
                KeystrokeSurfaceWork(
                    work: surface.statistics.since(before.work), grew: surface.glassContainer.frame.height != before.height, fileReads: reads.count - before.reads,
                    carets: view.statistics.layoutPasses - before.carets))
        }
        window.close()

        #expect(keystrokes.count == 400)
        #expect(keystrokes.allSatisfy { $0.work.textMeasures <= 1 })
        #expect(keystrokes.allSatisfy { $0.work.hostLayouts == ($0.grew ? 1 : 0) })
        #expect(keystrokes.allSatisfy { $0.work.chipReads == 0 && $0.fileReads == 0 && $0.carets == 0 })
        #expect(keystrokes.filter(\.grew).count >= 3)
        #expect(reads.count == 1)
        #expect(surface.chips.map(\.content.detail) == ["PDF"] && surface.chips.map(\.content.byteCount) == ["2.4 MB"])
    }

    @Test func returningToTheSameDraftReusesOnlyUnchangedPhotoPreviews() async throws {
        let fixture = ComposerControllerFixture()
        let surface = ComposerSurfaceTests.surface(fixture)
        let keeper = DraftKeeper(store: fixture.drafts)
        let configuration = ComposerConfiguration(
            model: fixture.controller.model, draftKey: ComposerFixture.draftKey, drafts: keeper, suggestions: ListSuggestions(names: []),
            time: fixture.time.timeSource, presentation: .offscreen(fixture.surfaces))
        let first = ComposerController(configuration: configuration)
        surface.bind(first)
        let image = try Self.photo(side: 1_200)
        let other = try Self.photo(side: 80)
        let paste = ComposerAttachment.image(try Data(contentsOf: other), typeIdentifier: "public.png")
        first.attach([.file(image), .file(other), paste])
        await surface.thumbnailsSettled()
        let original = surface.chips.map { $0.thumbnail != nil }

        surface.bind(fixture.controller)
        try Data("replaced".utf8).write(to: other, options: .atomic)
        surface.thumbnail = { _ in nil }
        let resumed = ComposerController(configuration: configuration)
        surface.bind(resumed)
        let firstFrame = surface.chips.map { $0.thumbnail != nil }
        await surface.thumbnailsSettled()
        let after = surface.chips.map { $0.thumbnail != nil }
        resumed.removeAttachment(at: 2)
        resumed.removeAttachment(at: 0)
        resumed.removeAttachment(at: 0)
        resumed.attach([.file(image), paste])
        await surface.thumbnailsSettled()
        let fresh = surface.chips.map { $0.thumbnail != nil }

        #expect(original == [true, true, true])
        #expect(firstFrame == [true, false, true])
        #expect(after == [true, false, true])
        #expect(fresh == [false, false])
    }

    /// A photo's chip shows the photo glyph as soon as it is attached, its picture not decoded on the main actor while
    /// it attaches, and its thumbnail, no larger than 180 pixels, once read.
    @Test func photoChipReadsItsThumbnailAfterItShows() async throws {
        let fixture = ComposerControllerFixture()
        let surface = ComposerSurfaceTests.surface(fixture)
        let photo = try Self.photo(side: 1_200)

        fixture.controller.attach([.file(photo)])
        let chip = try #require(surface.chips.first)
        let atAttach = (glyph: chip.showsGlyph, thumbnail: chip.thumbnail)
        await surface.thumbnailsSettled()

        #expect(atAttach.glyph && atAttach.thumbnail == nil)
        #expect(!chip.showsGlyph)
        let read = try #require(chip.thumbnail?.size)
        #expect(max(read.width, read.height) <= 180)
        #expect(read.width > 0)
    }

    /// A composer bound in a window on screen that is not key (the app launched in the background, as a login item) shows
    /// Send untinted and no Return hint. Becoming key enables Send, but the hint
    /// waits for the editor itself to receive the keyboard.
    @Test func sendStartsUntintedWhenBoundInAWindowThatIsNotKey() {
        let fixture = ComposerControllerFixture()
        let window = ComposerSurfaceBehaviourTests.window()
        fixture.controller.window = window
        let surface = ComposerSurfaceView(formatting: ComposerFormattingPreference())
        surface.frame = CGRect(x: 0, y: 0, width: 900, height: 100)
        surface.readKeyState = { _ in .notKey }

        surface.bind(fixture.controller)
        fixture.type("hello")
        ComposerSurfaceTests.lay(surface)
        let unkeyed = (tinted: surface.sendButton.isTinted, hint: !surface.returnHint.isHidden)
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
        ComposerSurfaceTests.lay(surface)
        window.close()

        #expect(!unkeyed.tinted && !unkeyed.hint)
        #expect(surface.sendButton.isTinted && !surface.sendButton.isPrimary && surface.returnHint.isHidden)
    }

    /// Gate 59 (2026-11-23): in a never-active test copy (whose window reads as key), a sheet took the key status and
    /// ended without the window becoming key again, and the composer was left refusing Send for good. After a sheet
    /// opens and closes over such a window (AppKit's sheet and key notifications, as the window posts them, with no
    /// window server), the composer still sends; a window that reads as not key still does not.
    @Test func aNeverActiveWindowStillSendsAfterASheetOpensAndCloses() {
        let fixture = ComposerControllerFixture()
        let window = ComposerSurfaceBehaviourTests.window()
        fixture.controller.window = window
        let surface = ComposerSurfaceView(formatting: ComposerFormattingPreference())
        surface.frame = CGRect(x: 0, y: 0, width: 900, height: 100)
        let screen = KeyStateBox()
        screen.state = .key
        surface.readKeyState = { _ in screen.state }
        surface.bind(fixture.controller)
        fixture.type("hello")
        ComposerSurfaceTests.lay(surface)

        NotificationCenter.default.post(name: NSWindow.willBeginSheetNotification, object: window)
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)
        NotificationCenter.default.post(name: NSWindow.didEndSheetNotification, object: window)
        ComposerSurfaceTests.lay(surface)
        let neverActive = (sends: surface.sendability.sends, tinted: surface.sendButton.isTinted)
        screen.state = .notKey
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)
        ComposerSurfaceTests.lay(surface)
        let person = surface.sendability.sends
        window.close()

        #expect(neverActive.sends && neverActive.tinted)
        #expect(!person)
    }

    /// A composer bound while its window is not yet on screen draws as a key window; when the window comes on screen
    /// without becoming key (an app opened in the background), Send loses its tint at once.
    @Test func sendFollowsTheKeyStateTheWindowComesOnScreenWith() {
        let fixture = ComposerControllerFixture()
        let window = ComposerSurfaceBehaviourTests.window()
        fixture.controller.window = window
        let surface = ComposerSurfaceView(formatting: ComposerFormattingPreference())
        surface.frame = CGRect(x: 0, y: 0, width: 900, height: 100)
        let screen = KeyStateBox()
        surface.readKeyState = { _ in screen.state }
        surface.bind(fixture.controller)
        fixture.type("hello")
        ComposerSurfaceTests.lay(surface)
        let offScreen = surface.sendButton.isTinted

        screen.state = .notKey
        NotificationCenter.default.post(name: NSWindow.didChangeOcclusionStateNotification, object: window)
        ComposerSurfaceTests.lay(surface)
        window.close()

        #expect(offScreen)
        #expect(!surface.sendButton.isTinted)
        #expect(surface.returnHint.isHidden)
    }

    /// A `side` x `side` PNG in the test's scratch folder.
    static func photo(side: CGFloat) throws -> URL {
        let url = try TestScratch.newFolder(named: "composer-photo").appendingPathComponent("capture.png")
        let image = NSImage(size: CGSize(width: side, height: side), flipped: false) { rect in
            NSColor.systemTeal.setFill()
            rect.fill()
            return true
        }
        guard let tiff = image.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        try png.write(to: url)
        return url
    }
}

/// What one keystroke cost the surface.
struct KeystrokeSurfaceWork {
    /// The surface's own counts.
    let work: ComposerSurfaceStatistics
    /// Whether the glass's height changed.
    let grew: Bool
    /// Chip files read.
    let fileReads: Int
    /// Caret geometry queries to TextKit.
    let carets: Int
}

/// How often a chip's file size was read.
@MainActor
final class FileSizeReads {
    /// The reads.
    var count = 0
}

/// The key state a test's window reports.
@MainActor
final class KeyStateBox {
    /// The state; `nil` while the window is not on screen.
    var state: WindowKeyState?
}
