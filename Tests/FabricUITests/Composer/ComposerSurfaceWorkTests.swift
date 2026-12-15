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
    /// A soft-wrapped word can be edited one character at a time, then removed without hiding the original line.
    @Test func deletingTheWrappedWordRestoresTheWholeFirstLine() throws {
        // Arrange
        let fixture = ComposerControllerFixture()
        let surface = ComposerSurfaceTests.surface(fixture, width: 320)
        surface.heightChanged = { ComposerSurfaceTests.lay(surface) }
        let editor = fixture.controller.textView
        let clip = try #require(editor.enclosingScrollView?.contentView)
        let initial = clip.bounds.height
        var prefix = ""
        let word = " review"

        // Act
        for _ in 0..<20 {
            for character in word { fixture.type(String(character)) }
            ComposerSurfaceTests.lay(surface)
            if clip.bounds.height > initial { break }
            prefix = editor.string
        }
        #expect(clip.bounds.height > initial)
        for _ in word { editor.deleteBackward(nil) }
        ComposerSurfaceTests.lay(surface)

        // Assert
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
        // Arrange
        let fixture = ComposerControllerFixture()
        let window = ComposerSurfaceBehaviourTests.window()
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

        // Act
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

        // Assert
        #expect(keystrokes.count == 400)
        #expect(keystrokes.allSatisfy { $0.work.textMeasures <= 1 })
        #expect(keystrokes.allSatisfy { $0.work.hostLayouts == ($0.grew ? 1 : 0) })
        #expect(keystrokes.allSatisfy { $0.work.chipReads == 0 && $0.fileReads == 0 && $0.carets == 0 })
        #expect(keystrokes.filter(\.grew).count >= 3)
        #expect(reads.count == 1)
        #expect(surface.chips.map(\.content.detail) == ["PDF"] && surface.chips.map(\.content.byteCount) == ["2.4 MB"])
    }

    @Test func returningToTheSameDraftReusesOnlyUnchangedPhotoPreviews() async throws {
        // Arrange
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

        // Act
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

        // Assert
        #expect(original == [true, true, true])
        #expect(firstFrame == [true, false, true])
        #expect(after == [true, false, true])
        #expect(fresh == [false, false])
    }

    /// A photo's chip shows the photo glyph as soon as it is attached, its picture not decoded on the main actor while
    /// it attaches, and its thumbnail, no larger than 180 pixels, once read.
    @Test func photoChipReadsItsThumbnailAfterItShows() async throws {
        // Arrange
        let fixture = ComposerControllerFixture()
        let surface = ComposerSurfaceTests.surface(fixture)
        let photo = try Self.photo(side: 1_200)

        // Act
        fixture.controller.attach([.file(photo)])
        let chip = try #require(surface.chips.first)
        let atAttach = (glyph: chip.showsGlyph, thumbnail: chip.thumbnail)
        await surface.thumbnailsSettled()

        // Assert
        #expect(atAttach.glyph && atAttach.thumbnail == nil)
        #expect(!chip.showsGlyph)
        let read = try #require(chip.thumbnail?.size)
        #expect(max(read.width, read.height) <= 180)
        #expect(read.width > 0)
    }

    /// A composer bound in a window on screen that is not key (the app launched in the background, as a login item) shows
    /// Send untinted and no Return hint from the first keystroke; the window becoming key tints Send.
    @Test func sendStartsUntintedWhenBoundInAWindowThatIsNotKey() {
        // Arrange
        let fixture = ComposerControllerFixture()
        let window = ComposerSurfaceBehaviourTests.window()
        fixture.controller.window = window
        let surface = ComposerSurfaceView(formatting: ComposerFormattingPreference())
        surface.frame = CGRect(x: 0, y: 0, width: 900, height: 100)
        surface.readKeyState = { _ in .notKey }

        // Act
        surface.bind(fixture.controller)
        fixture.type("hello")
        ComposerSurfaceTests.lay(surface)
        let unkeyed = (tinted: surface.sendButton.isTinted, hint: !surface.returnHint.isHidden)
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
        ComposerSurfaceTests.lay(surface)
        window.close()

        // Assert
        #expect(!unkeyed.tinted && !unkeyed.hint)
        #expect(surface.sendButton.isTinted && !surface.returnHint.isHidden)
    }

    /// Gate 59 (2026-11-23): in a never-active test copy (whose window reads as key), a sheet took the key status and
    /// ended without the window becoming key again, and the composer was left refusing Send for good. After a sheet
    /// opens and closes over such a window (AppKit's sheet and key notifications, as the window posts them, with no
    /// window server), the composer still sends; a window that reads as not key still does not.
    @Test func aNeverActiveWindowStillSendsAfterASheetOpensAndCloses() {
        // Arrange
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

        // Act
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

        // Assert
        #expect(neverActive.sends && neverActive.tinted)
        #expect(!person)
    }

    /// A composer bound while its window is not yet on screen draws as a key window; when the window comes on screen
    /// without becoming key (an app opened in the background), Send loses its tint at once.
    @Test func sendFollowsTheKeyStateTheWindowComesOnScreenWith() {
        // Arrange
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

        // Act
        screen.state = .notKey
        NotificationCenter.default.post(name: NSWindow.didChangeOcclusionStateNotification, object: window)
        ComposerSurfaceTests.lay(surface)
        window.close()

        // Assert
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
