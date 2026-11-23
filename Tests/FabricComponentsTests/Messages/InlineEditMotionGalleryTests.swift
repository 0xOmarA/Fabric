import AppKit
import FabricComponents
import FabricTestTime
import Testing

/// B48 authors the transition on the real native editor's presentation before its model frame moves again.
@MainActor
struct InlineEditMotionGalleryTests {
    /// Text-sized geometry maps to the editor-sized destination at the same anchor.
    @Test func matchedGeometryScalesFromTheOriginalTextAtTheNativeAnchor() {
        // Arrange
        let text = CGRect(x: 96, y: 32, width: 140, height: 34)
        let editor = CGRect(x: 64, y: 10, width: 310, height: 120)

        // Act
        let match = InlineEditMotion.matching(text, to: editor, anchor: CGPoint(x: 0.5, y: 0.5))

        // Assert
        #expect(match.tx == -53 && match.ty == -21)
        #expect(abs(match.a * 310 - 140) < 0.001)
        #expect(abs(match.d * 120 - 34) < 0.001)
    }

    /// The viewport can advance the measured 77 pt change in both directions without moving under Reduce Motion.
    @Test func theEditorHeightMovesThroughBothEndpoints() {
        // Arrange
        let motion = InlineEditMotion(duration: 0.25, fadesOnly: false)
        let reduced = InlineEditMotion(duration: 0.15, fadesOnly: true)
        let message: CGFloat = 39
        let editor: CGFloat = 116

        // Act
        let opening = [0.0, 0.05, 0.125, 0.25].map { motion.height(from: message, to: editor, elapsed: $0) }
        let closing = [0.0, 0.05, 0.125, 0.25].map { motion.height(from: editor, to: message, elapsed: $0) }

        // Assert
        #expect(opening.first == message && opening.last == editor)
        #expect(closing.first == editor && closing.last == message)
        #expect(zip(opening, opening.dropFirst()).allSatisfy { $0.0 < $0.1 })
        #expect(zip(closing, closing.dropFirst()).allSatisfy { $0.0 > $0.1 })
        #expect(reduced.height(from: message, to: editor, elapsed: 0) == editor)
    }

    /// The actual hosted target takes a 250 ms geometry transition or a 150 ms crossfade.
    @Test(arguments: ComponentGalleryAppearance.allCases, [false, true])
    func enteringKeepsTheNativeEditorFrameDuringTheAuthoredTransition(
        appearance: ComponentGalleryAppearance, reducesMotion: Bool
    ) throws {
        // Arrange
        let editor = NSTextField(string: "Editing a message")
        let cover = InlineEditCover(
            editor: editor, textColumn: 52, background: .windowBackgroundColor, highlight: NSColor.systemYellow.withAlphaComponent(0.12))
        let final = CGRect(x: 64, y: 10, width: 310, height: 120)
        editor.frame = final
        let viewSize = CGSize(width: 408, height: 138)
        cover.frame.size = viewSize
        let source = cover.convert(CGRect(x: 96, y: 32, width: 140, height: 34), to: nil)

        // Act
        cover.enter(fromWindow: source, motion: .init(duration: reducesMotion ? 0.15 : 0.25, fadesOnly: reducesMotion))
        let geometry = editor.layer?.animation(forKey: "inline-edit-geometry") as? CABasicAnimation
        let fade = editor.layer?.animation(forKey: "inline-edit-opacity") as? CABasicAnimation
        let bitmap = try #require(ComponentGallery.bitmap(size: viewSize, appearance: appearance) { _ in
            let panel = MessageGalleryPictures.panel(CGRect(origin: .zero, size: viewSize))
            panel.contentViewMargins = .zero
            panel.addSubview(cover)
            return panel
        })

        // Assert
        try MessageGalleryPictures.save(bitmap, as: "inline-edit-\(appearance)-\(reducesMotion)")
        #expect(editor.frame == final && bitmap.pixelsHigh == 276)
        #expect(reducesMotion ? geometry == nil && fade?.duration == 0.15 : geometry?.duration == 0.25 && fade == nil)
        #expect(geometry == nil || geometry?.fromValue as? NSValue != geometry?.toValue as? NSValue)
    }

    /// An exiting visual is passive and drops independently of native row or editor readiness.
    @Test func departureCannotTakeInputAndRemovesItsVisualAtTheDeadline() async throws {
        // Arrange
        _ = NSApplication.shared
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 408, height: 140), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let host = try #require(window.contentView)
        let editor = NSTextField(string: "Editing a message")
        let cover = InlineEditCover(
            editor: editor, textColumn: 52, background: .windowBackgroundColor, highlight: NSColor.systemYellow.withAlphaComponent(0.12))
        cover.frame = host.bounds
        host.addSubview(cover)
        editor.frame = CGRect(x: 64, y: 10, width: 310, height: 120)
        let distance = try #require(cover.departingEditor())
        let clock = ManualClock()
        let deadline = clock.now.advanced(by: .milliseconds(150))
        let completed = AsyncStream<Bool>.makeStream()
        cover.removeFromSuperview()

        // Act
        distance.leave(
            in: host, toWindow: nil, motion: .init(duration: 0.15, fadesOnly: true),
            wait: { try await clock.sleep(until: deadline, tolerance: nil) }
        ) {
            completed.continuation.yield(true)
            completed.continuation.finish()
        }
        await clock.sleepers(atLeast: 1)
        await clock.advance(by: .milliseconds(149))
        let passive = distance.hitTest(distance.frame.origin) == nil && !distance.isAccessibilityElement()
        let activeVisual = distance.isDescendant(of: host)
        await clock.advance(by: .milliseconds(1))
        var phases = completed.stream.makeAsyncIterator()
        let ended = await phases.next()
        window.close()

        // Assert
        #expect(passive && activeVisual)
        #expect(ended == true && !distance.isDescendant(of: host))
    }
}
