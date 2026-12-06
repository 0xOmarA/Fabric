import AppKit
import FabricComponents
import FabricCore
import FabricTestScratchTesting
import Testing

@testable import FabricUI

/// A hover look belongs to the one thing under the pointer now (the owner's report of 2026-11-16: scrolling through a
/// conversation under a still pointer underlined every sender name that passed it, nine at once, and each kept its
/// underline). The transcript is scrolled for real under a pointer resting in the names' column, a few points at a time
/// and far enough that rows are set aside and reused, and AppKit's events are played as the owner saw them (an enter for
/// each area that comes under the pointer, no exit for one carried away: `PointerPath.scrolled()`) and as they come on
/// the pointer's next move (`settle()`). After each step at most one name draws its underline, read from what the name
/// target draws, and it is the name under the pointer; where the pointer is over no name, none does. The emoji
/// picker's grid, the second list with the same fault, is held to the same rule.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct HoverFollowsScrollTests {
    /// How AppKit's events arrive during the scroll.
    enum Events: CaseIterable, CustomStringConvertible {
        /// Enters only, as the owner saw it.
        case entersOnly
        /// The enters and exits of the pointer's next move.
        case nextMove

        var description: String {
            switch self {
            case .entersOnly: "enters only"
            case .nextMove: "next move"
            }
        }
    }

    @Test(arguments: Events.allCases)
    func onlyTheNameUnderAStillPointerIsUnderlinedAfterEachScroll(_ events: Events) async throws {
        // Arrange
        let scene = try await LinkScene.make(messages: 80, contents: [:])
        let window = scene.window
        let clip = window.timeline.scrollView.contentView
        let shown = clip.convert(clip.bounds, to: nil)
        let target = try #require(
            Self.names(in: window).min { abs($0.convert($0.bounds, to: nil).midY - shown.midY) < abs($1.convert($1.bounds, to: nil).midY - shown.midY) })
        let frame = target.convert(target.bounds, to: nil)
        let resting = CGPoint(x: frame.minX + 3, y: frame.midY + 0.25)
        let pointer = PointerPath(window: window.window)
        pointer.move(to: resting)
        window.timeline.pointerSource = { resting }
        let before = Self.underlined(in: window)

        // Act
        var steps: [(drawn: [ObjectIdentifier], under: [ObjectIdentifier])] = []
        for _ in 0..<70 {
            scene.scroll(by: 13)
            switch events {
            case .entersOnly: pointer.scrolled()
            case .nextMove: pointer.settle()
            }
            let under = (pointer.view(at: resting) as? SenderTargetView).flatMap { Self.isName($0) ? [ObjectIdentifier($0)] : nil } ?? []
            steps.append((Self.underlined(in: window).map(ObjectIdentifier.init), under))
        }
        await scene.close()

        // Assert
        #expect(before.map(ObjectIdentifier.init) == [ObjectIdentifier(target)])
        #expect(steps.contains { $0.under.isEmpty }, "some step leaves the pointer over no name")
        #expect(Set(steps.compactMap(\.under.first)).count > 3, "the scroll brings several names under the pointer")
        let wrong = steps.enumerated().filter { $0.element.drawn != $0.element.under }.map { "step \($0.offset): drawn \($0.element.drawn.count), under \($0.element.under.count)" }
        #expect(wrong.isEmpty, "\(events): \(wrong)")
    }

    /// The emoji picker's grid scrolled under a pointer resting on it, 13 pt at a time: after each step the hovered emoji
    /// is the one under the pointer now, and none while the pointer lies over a section's title.
    @Test func theHoveredEmojiIsTheOneUnderAStillPointerAfterEachScroll() throws {
        // Arrange
        let picker = EmojiPickerController(preferences: ComposerFormattingPreference(), presentation: .offscreen(SurfaceRecorder()), frequentlyUsed: ["👍", "🎉"]).pickerView
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: EmojiPickerController.size), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = picker
        picker.frame = CGRect(origin: .zero, size: EmojiPickerController.size)
        picker.layoutSubtreeIfNeeded()
        let grid = picker.grid
        let clip = picker.scroll.contentView
        let shown = clip.convert(clip.bounds, to: nil)
        let resting = CGPoint(x: shown.midX, y: shown.midY)
        let pointer = PointerPath(window: window)
        picker.pointerSource = { resting }
        pointer.move(to: resting)
        let first = grid.hovered

        // Act
        var steps: [(hovered: String?, under: String?)] = []
        for _ in 0..<150 {
            clip.scroll(to: CGPoint(x: 0, y: clip.bounds.minY + 13))
            picker.scroll.reflectScrolledClipView(clip)
            let under = grid.layout.index(at: grid.convert(resting, from: nil)).map { grid.layout.items[$0].entry.emoji }
            steps.append((grid.hoveredEntry?.emoji, under))
        }
        window.close()

        // Assert
        #expect(first != nil)
        #expect(steps.contains { $0.under == nil }, "some step leaves the pointer over a title")
        #expect(Set(steps.compactMap(\.under)).count > 5, "the scroll brings other emoji under the pointer")
        #expect(steps.allSatisfy { $0.hovered == $0.under }, "\(steps.enumerated().filter { $0.element.hovered != $0.element.under }.map(\.offset))")
    }

    /// Two names in one window, the pointer's exit from the first never sent (an area replaced while the pointer was in
    /// it): lighting the second drops the first's underline, so the window never shows two.
    @Test func lightingANameDropsTheUnderlineOfTheOneLitBefore() throws {
        // Arrange
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 300, height: 100), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let host = NSView(frame: CGRect(x: 0, y: 0, width: 300, height: 100))
        window.contentView = host
        let font = NSFont.systemFont(ofSize: 15, weight: .bold)
        let names = try [CGRect(x: 10, y: 10, width: 120, height: 20), CGRect(x: 10, y: 60, width: 120, height: 20)].map { frame in
            let target = SenderTargetView(frame: frame)
            target.part = .name(font: font, colour: .labelColor)
            target.sender = try UserId("@alice:example.org")
            host.addSubview(target)
            return target
        }
        let middle = { (view: NSView) in view.convert(CGPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil) }

        // Act
        names[0].pointerIsAt(middle(names[0]))
        let first = names.map(Self.draws)
        names[1].pointerIsAt(middle(names[1]))
        let second = names.map(Self.draws)
        window.close()

        // Assert
        #expect(first == [true, false])
        #expect(second == [false, true])
    }

    // MARK: Support

    /// The sender name targets of the shown rows.
    static func names(in window: TimelineWindow) -> [SenderTargetView] {
        window.rowViews().values.map(\.senderNameTarget).filter { !$0.isHiddenOrHasHiddenAncestor && isName($0) }
    }

    /// Whether `target` covers a name (not a picture).
    static func isName(_ target: SenderTargetView) -> Bool {
        if case .name = target.part {
            return true
        }
        return false
    }

    /// The name targets of every row view the table holds that draw their underline, read from what each draws.
    static func underlined(in window: TimelineWindow) -> [SenderTargetView] {
        var targets: [SenderTargetView] = []
        window.timeline.table.enumerateAvailableRowViews { view, _ in
            if let row = view as? TimelineRowView {
                targets.append(row.senderNameTarget)
            }
        }
        return targets.filter { !$0.isHiddenOrHasHiddenAncestor && draws($0) }
    }

    /// Whether `target` paints anything: it draws nothing but the underline.
    static func draws(_ target: SenderTargetView) -> Bool {
        guard target.bounds.width >= 1, target.bounds.height >= 1, let bitmap = target.bitmapImageRepForCachingDisplay(in: target.bounds) else {
            return false
        }
        target.cacheDisplay(in: target.bounds, to: bitmap)
        for y in 0..<bitmap.pixelsHigh {
            for x in 0..<bitmap.pixelsWide where (bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.1 {
                return true
            }
        }
        return false
    }
}
