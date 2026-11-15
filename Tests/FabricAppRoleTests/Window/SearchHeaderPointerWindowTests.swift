import AppKit
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricSearch
import FabricTestScratchTesting
import FabricUI
import Testing

/// The search header's controls in the main window as the app composes it (hover batch B16): the results card's scope
/// chips, its tabs, and the close circle the conversation header carries while a conversation is beside the results. In
/// that layout, with the conversation header's own tabs and buttons beside them, the window's hit test reaches each one
/// where it is drawn, so each shows the pointing hand there; the tabs and the close circle act on the first click from
/// another app; and the pointer, moved through the chips as AppKit tracks it, lights only the unchosen chip it is over
/// and leaves nothing lit once it goes.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct SearchHeaderPointerWindowTests {
    @Test func headerControlsAnswerThePointerInTheMainWindow() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 2, messages: 2)
        let controller = open.window
        let window = try #require(controller.window)
        SearchWindowTests.resize(window, to: NSSize(width: 1440, height: 900))
        await open.scene.settled { open.session.show(open.rooms[0], anchor: .liveEnd, thread: .main) }
        let search = try #require(controller.search)
        await open.scene.settled { search.search(for: "message") }
        await open.scene.settle { search.results.content?.cards.count == 4 }
        let card = try #require(search.results.content?.cards.first { $0.hit.room == open.rooms[1] })
        await open.scene.settled { search.results.choose(card.hit.event) }
        await open.scene.settle { open.session.shownRoom == open.rooms[1] }
        SearchWindowTests.resize(window, to: NSSize(width: 1440, height: 900))
        let header = search.results.header
        let chips = header.scope.chips
        let tabs = header.tabs
        let circle = search.besideClose
        let pointer = ChipPointer(window: window, chips: chips)
        let outside = Self.middle(of: controller.split.view, in: window, offset: CGPoint(x: 0, y: -200))

        // Act
        let hits = (chips + tabs + [circle.button]).map { control in
            let point = Self.middle(of: control, in: window)
            let hit = window.contentView?.hitTest(point)
            return (hit: hit.map { $0 === control || $0.isDescendant(of: control) } ?? false, firstClick: hit?.acceptsFirstMouse(for: Self.down(at: point, in: window)) ?? false)
        }
        let hands = chips.map { $0.pointerHand.shape(at: Self.middle(of: $0, in: window)) } + tabs.compactMap { $0 as? KeyStopButton }.map { $0.pointerHand.shape(at: Self.middle(of: $0, in: window)) }
            + [circle.button.pointerHand.shape(at: Self.middle(of: circle.button, in: window))]
        var fills: [[String]] = []
        let chipCount = chips.count
        if chipCount == 2 {
            for point in [outside, Self.middle(of: chips[1], in: window), Self.middle(of: chips[0], in: window), Self.middle(of: chips[1], in: window), outside] {
                pointer.move(to: point)
                fills.append(Self.fills(of: chips, under: header))
            }
        }
        await open.close()

        // Assert
        #expect(chipCount == 2, "the scope chips Everywhere and In #room")
        #expect(tabs.count == SearchTab.allCases.count)
        #expect(controller.header.subviews.contains(circle))
        #expect(hits.map(\.hit) == Array(repeating: true, count: hits.count), "a control the window's hit test does not reach where it is drawn: \(hits.map(\.hit))")
        #expect(hits.suffix(tabs.count + 1).map(\.firstClick) == Array(repeating: true, count: tabs.count + 1), "\(hits.map(\.firstClick))")
        #expect(hands == Array(repeating: .pointingHand, count: chips.count + tabs.count + 1), "\(hands)")
        #expect(fills == [["chosen", "card"], ["chosen", "rowHover"], ["chosen", "card"], ["chosen", "rowHover"], ["chosen", "card"]], "\(fills)")
    }

    /// The middle of `view`, moved by `offset`, in `window`'s coordinates.
    static func middle(of view: NSView, in window: NSWindow, offset: CGPoint = .zero) -> CGPoint {
        let frame = view.convert(view.bounds, to: nil)
        return CGPoint(x: frame.midX + offset.x, y: frame.midY + offset.y)
    }

    /// A left mouse-down at `point` of `window`, as AppKit asks the first click with.
    static func down(at point: CGPoint, in window: NSWindow) -> NSEvent? {
        NSEvent.mouseEvent(
            with: .leftMouseDown, location: point, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0,
            clickCount: 1, pressure: 1)
    }

    /// Each chip's fill as its layer holds it after its layout: `rowHover`, `chosen`, `card` or `other`.
    static func fills(of chips: [SearchScopeChip], under header: NSView) -> [String] {
        let appearance = DesignAppearance(header.effectiveAppearance)
        return chips.map { chip in
            chip.layoutSubtreeIfNeeded()
            let fill = chip.layer?.backgroundColor?.components
            for (name, role) in [("rowHover", ColourRole.rowHover), ("chosen", .filterChipChosen), ("card", .cardBackground)]
            where FabricColor.resolved(role, in: appearance).color.cgColor.components == fill {
                return name
            }
            return "other"
        }
    }
}

/// The pointer moved over the scope chips as AppKit tracks it: each enter-and-exit area of a chip gets its enter, exit
/// and moves at the window point, measured over the chip's frame in the window (its areas are `inVisibleRect`). Nothing
/// reaches the screen or the real pointer.
@MainActor
private final class ChipPointer {
    let window: NSWindow
    let chips: [SearchScopeChip]
    /// The chips the pointer is over.
    private var inside: Set<ObjectIdentifier> = []

    init(window: NSWindow, chips: [SearchScopeChip]) {
        self.window = window
        self.chips = chips
    }

    func move(to point: CGPoint) {
        guard let event = NSEvent.mouseEvent(
            with: .mouseMoved, location: point, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0,
            clickCount: 0, pressure: 0)
        else {
            Issue.record("no move event at \(point)")
            return
        }
        for chip in chips {
            let over = chip.convert(chip.bounds, to: nil).contains(point)
            let was = inside.contains(ObjectIdentifier(chip))
            let owners = chip.trackingAreas.filter { $0.options.contains(.mouseEnteredAndExited) }.compactMap { $0.owner as? NSResponder }
            for owner in owners {
                if over && !was {
                    owner.mouseEntered(with: event)
                } else if !over && was {
                    owner.mouseExited(with: event)
                }
                if over {
                    owner.mouseMoved(with: event)
                }
            }
            if over {
                inside.insert(ObjectIdentifier(chip))
            } else {
                inside.remove(ObjectIdentifier(chip))
            }
        }
        window.layoutIfNeeded()
    }
}
