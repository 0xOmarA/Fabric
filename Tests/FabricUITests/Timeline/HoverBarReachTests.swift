import AppKit
import FabricCore
import FabricPresentation
import FabricSync
import FabricTestScratchTesting
import Testing

@testable import FabricUI

/// The hover bar's whole area belongs to the message it shows for (DESIGN.md C51, Slack's message actions,
/// `message-actions/001`): the bar sits 18 pt above its row's top, over the row before, and the pointer anywhere on it
/// keeps the bar where it is and its message hovered; leaving it onto another row moves the hover there. Each test walks
/// a pointer path through the real row views and the real bar of a timeline in a window, with enter and exit events
/// delivered as AppKit delivers them from the views' own tracking areas, in both orders AppKit may use.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct HoverBarReachTests {
    /// The order a pointer move's exit and enter events arrive in. AppKit gives no promise, so each path runs in both.
    enum Order: CaseIterable, CustomStringConvertible {
        /// The areas left first.
        case exitsFirst
        /// The areas entered first.
        case entersFirst

        var description: String {
            switch self {
            case .exitsFirst: "exits first"
            case .entersFirst: "enters first"
            }
        }
    }

    /// The pointer goes from the hovered row into the bar's lower half, across the line between the rows into its upper
    /// half, over the row before: the bar stays where it was, its row keeps its hover look and the row under the bar takes
    /// none. Every cell is hit over its full height, its part over the row before included, and a press on the Reply cell
    /// at its top acts on the bar's message.
    @Test(arguments: Order.allCases, [LayoutDirection.leftToRight, .rightToLeft])
    func barStaysAcrossTheRowLineAndItsTopHalfActsOnItsMessage(order: Order, direction: LayoutDirection) async throws {
        // Arrange
        let scene = try await HoverScene.make(direction: direction)
        let pointer = PointerPath(window: scene.window.window, order: order)
        pointer.move(to: scene.inLowerRowAwayFromBar)
        let bar = scene.barFrame()
        let cell = try scene.cellFrame(.reply)
        let x = cell.midX
        let line = scene.line

        // Act
        var seen: [String] = []
        for (name, y) in [("below the bar", bar.minY - 3), ("bar's lower half", line - 4), ("bar's upper half", line + 4), ("cell's top", cell.maxY - 1)] {
            pointer.move(to: CGPoint(x: x, y: y))
            seen.append("\(name): \(scene.state())")
        }
        var missed: [String] = []
        for cell in scene.window.timeline.hoverBar.cells {
            let frame = try scene.cellFrame(cell)
            for y in [frame.minY + 1, frame.maxY - 1] where scene.hitCell(at: CGPoint(x: frame.midX, y: y))?.barCell != cell {
                missed.append("\(cell) at \(y)")
            }
        }
        let target = try #require(scene.hitCell(at: CGPoint(x: x, y: cell.maxY - 1)), "\(seen)")
        target.performClick(nil)
        let barAfter = scene.barFrame()
        let performed = scene.window.actions.performed
        await scene.close()

        // Assert
        let expected = scene.hoveredLower
        #expect(seen.allSatisfy { $0.hasSuffix(expected) }, "\(seen)")
        #expect(barAfter == bar, "bar moved from \(bar) to \(barAfter)")
        #expect(cell.maxY > line + 8, "the cell reaches over the row above: \(cell), line \(line)")
        #expect(missed.isEmpty, "\(missed)")
        #expect(target.barCell == .reply)
        #expect(performed.last == PerformedAction(action: .reply, row: scene.lower.id), "\(performed)")
    }

    /// Leaving the bar upward, over the row before, hands that row the hover at once and the bar moves above it.
    @Test(arguments: Order.allCases, [LayoutDirection.leftToRight, .rightToLeft])
    func leavingTheBarUpwardHoversTheRowAbove(order: Order, direction: LayoutDirection) async throws {
        // Arrange
        let scene = try await HoverScene.make(direction: direction)
        let pointer = PointerPath(window: scene.window.window, order: order)
        pointer.move(to: scene.inLowerRowAwayFromBar)
        let bar = scene.barFrame()
        let x = bar.midX
        pointer.move(to: CGPoint(x: x, y: bar.minY + 2))
        pointer.move(to: CGPoint(x: x, y: bar.maxY - 2))
        let held = (state: scene.state(), bar: scene.barFrame())

        // Act
        pointer.move(to: CGPoint(x: x, y: bar.maxY + 2))
        let state = scene.state()
        let moved = scene.barFrame()
        let upperTop = scene.upperRowFrame().maxY
        await scene.close()

        // Assert
        #expect(held.state == scene.hoveredLower && held.bar == bar, "before leaving: \(held)")
        #expect(state == scene.hoveredUpper, "\(state)")
        #expect(abs(moved.maxY - (upperTop + FabricMetric[.hoverBarRise])) < 0.5 || abs(moved.maxY - (upperTop - 8)) < 0.5, "\(moved), row top \(upperTop)")
    }

    /// Leaving the bar sideways over the row before hands that row the hover; leaving it sideways over its own row changes
    /// nothing; leaving it to where no row is (past the window's edge) takes the bar away and every row's hover look. The
    /// pointer leaves past the bar's end nearest the card's edge: its trailing end, the left in a right-to-left language.
    @Test(arguments: Order.allCases, [LayoutDirection.leftToRight, .rightToLeft])
    func leavingTheBarSidewaysFollowsWhatIsUnderThePointer(order: Order, direction: LayoutDirection) async throws {
        // Arrange
        let scene = try await HoverScene.make(direction: direction)
        let pointer = PointerPath(window: scene.window.window, order: order)
        pointer.move(to: scene.inLowerRowAwayFromBar)
        let bar = scene.barFrame()
        let inside = direction == .leftToRight ? bar.maxX - 2 : bar.minX + 2
        let outside = direction == .leftToRight ? bar.maxX + 4 : bar.minX - 4
        let beyondWindow = direction == .leftToRight ? scene.window.window.frame.width + 20 : -20

        // Act
        pointer.move(to: CGPoint(x: inside, y: scene.line - 4))
        pointer.move(to: CGPoint(x: outside, y: scene.line - 4))
        let besideOwnRow = (scene.state(), scene.barFrame())
        pointer.move(to: CGPoint(x: inside, y: scene.line - 4))
        pointer.move(to: CGPoint(x: inside, y: scene.line + 4))
        let overRowAbove = (scene.state(), scene.barFrame())
        pointer.move(to: CGPoint(x: outside, y: scene.line + 4))
        let besideRowAbove = scene.state()
        let barAbove = scene.barFrame()
        pointer.move(to: CGPoint(x: barAbove.midX, y: barAbove.midY))
        pointer.move(to: CGPoint(x: beyondWindow, y: barAbove.midY))
        let gone = (scene.state(), scene.window.timeline.hoverBar.isHidden)
        await scene.close()

        // Assert
        #expect(besideOwnRow.0 == scene.hoveredLower && besideOwnRow.1 == bar, "\(besideOwnRow)")
        #expect(overRowAbove.0 == scene.hoveredLower && overRowAbove.1 == bar, "in the bar over the row above: \(overRowAbove)")
        #expect(besideRowAbove == scene.hoveredUpper, "\(besideRowAbove)")
        #expect(gone.0 == "none hovered" && gone.1, "\(gone)")
    }

    /// Scrolling with the pointer resting on the bar's upper half: rows move under a pointer that did not move, and the
    /// hover is decided again from where the pointer is. A small scroll keeps the pointer on the bar, which moves with its
    /// message, and the message stays hovered; a long one takes the bar's message away from under the pointer, and the
    /// row now under it takes the hover and the bar at once, none sticking to the message that scrolled away.
    @Test(arguments: [LayoutDirection.leftToRight, .rightToLeft])
    func scrollingUnderARestingPointerHoversWhatIsUnderIt(direction: LayoutDirection) async throws {
        // Arrange
        let scene = try await HoverScene.make(direction: direction, messages: 40)
        let pointer = PointerPath(window: scene.window.window, order: .exitsFirst)
        pointer.move(to: scene.inLowerRowAwayFromBar)
        let bar = scene.barFrame()
        let resting = CGPoint(x: bar.midX, y: scene.line + 4)
        pointer.move(to: CGPoint(x: bar.midX, y: bar.minY + 2))
        pointer.move(to: resting)
        scene.window.timeline.pointerSource = { resting }
        let before = (state: scene.state(), lower: scene.lowerRowFrame())

        // Act
        scene.scroll(by: 6)
        let small = (state: scene.state(), bar: scene.barFrame(), lower: scene.lowerRowFrame())
        scene.scroll(by: 160)
        let long = (state: scene.state(), hovered: scene.window.timeline.hoveredItem, under: scene.rowItem(under: resting), bar: scene.barFrame())
        let underFrame = long.under.map(scene.frame(of:)) ?? .null
        await scene.close()

        // Assert
        #expect(before.state == scene.hoveredLower, "\(before.state)")
        #expect(small.state == scene.hoveredLower, "\(small.state)")
        #expect(small.lower.minY != before.lower.minY, "the small scroll moved the rows")
        #expect(abs((small.bar.minY - bar.minY) - (small.lower.minY - before.lower.minY)) < 0.5, "the bar moved with its message: \(small.bar) from \(bar)")
        #expect(small.bar.contains(resting))
        let under = try #require(long.under, "a row is under the pointer after the long scroll")
        #expect(under.id != scene.lower.id && under.id != scene.upper.id, "\(long.state)")
        #expect(long.hovered == under.id, "\(long.state)")
        #expect(abs(long.bar.maxY - (underFrame.maxY + FabricMetric[.hoverBarRise])) < 0.5, "\(long.bar) over \(underFrame)")
    }

    /// The bar's emoji draw pressed where the account gave that reaction on the bar's own message: moving the pointer
    /// from a message the account did not react to onto one it reacted 👀 to, and back, the same three emoji show over
    /// each and only the reacted message's 👀 draws pressed (C51).
    @Test(arguments: [LayoutDirection.leftToRight, .rightToLeft])
    func barDrawsPressedTheReactionsOfItsOwnMessage(direction: LayoutDirection) async throws {
        // Arrange
        let scene = try await HoverScene.make(direction: direction, ownReaction: "👀")
        let pointer = PointerPath(window: scene.window.window, order: .exitsFirst)
        let upper = scene.upperRowFrame()

        // Act
        var seen: [String] = []
        for (name, point) in [
            ("lower", scene.inLowerRowAwayFromBar), ("upper", CGPoint(x: upper.midX, y: upper.maxY - 4)), ("lower again", scene.inLowerRowAwayFromBar),
            ("upper again", CGPoint(x: upper.midX, y: upper.maxY - 4)),
        ] {
            pointer.move(to: point)
            seen.append("\(name): \(scene.state()), pressed \(scene.pressedEmoji())")
        }
        await scene.close()

        // Assert
        #expect(
            seen == [
                "lower: \(scene.hoveredLower), pressed []", "upper: \(scene.hoveredUpper), pressed [\"👀\"]",
                "lower again: \(scene.hoveredLower), pressed []", "upper again: \(scene.hoveredUpper), pressed [\"👀\"]",
            ], "\(seen)")
    }
}

/// Messages from two people taking turns in a timeline window; `lower` is the one at the middle of the window, far enough
/// from the list's top that its bar sits above its top, over `upper`, the one before it. Frames are in window
/// coordinates, where y grows upward.
@MainActor
struct HoverScene {
    let window: TimelineWindow
    let upper: TimelineItem
    let lower: TimelineItem

    /// The scene in `direction` with `messages` messages, the account's `ownReaction` on the first when given, the rows
    /// laid out.
    static func make(direction: LayoutDirection, messages: Int = 2, ownReaction: String? = nil) async throws -> HoverScene {
        let store = try await ListsStore.make()
        let room = try RoomId("!reach:example.org")
        try await store.join(room, name: "Reach", members: [ListsStore.alice, ListsStore.bob])
        try await store.sync(
            (0..<messages).map { index in
                ListsMessage("$m\(index)", in: room, from: index.isMultiple(of: 2) ? ListsStore.alice : ListsStore.bob, body: "message \(index)",
                    at: 1_699_950_000_000 + Int64(index) * 400_000)
            }
                + (ownReaction.map { key in
                    [
                        ListsMessage(
                            "$own", in: room, from: ListsStore.me, type: "m.reaction",
                            content: #"{"m.relates_to":{"rel_type":"m.annotation","event_id":"$m0","key":"\#(key)"}}"#, at: 1_699_950_000_000 + Int64(messages) * 400_000)
                    ]
                } ?? []))
        let window = TimelineWindow(store: store)
        window.timeline.view.userInterfaceLayoutDirection = direction == .rightToLeft ? .rightToLeft : .leftToRight
        _ = await window.show(room)
        window.layout()
        let items = window.timeline.displayed
        let rows = window.rowViews()
        let middle = CGPoint(x: TimelineWindow.size.width / 2, y: TimelineWindow.size.height / 2)
        let lowerIndex =
            messages == 2
            ? try #require(items.firstIndex { $0.id == .item(.event(try EventId("$m1"))) })
            : try #require(rows.first { $0.value.convert($0.value.bounds, to: nil).contains(middle) }?.key)
        let lower = items[lowerIndex]
        let upper = items[lowerIndex - 1]
        let scene = HoverScene(window: window, upper: upper, lower: lower)
        try #require(scene.upperRowFrame().minY == scene.lowerRowFrame().maxY, "the rows touch")
        return scene
    }

    /// Scrolls the list `points` towards older messages, as a scroll wheel does, the pointer staying where it is.
    func scroll(by points: CGFloat) {
        let clip = window.timeline.scrollView.contentView
        clip.scroll(to: CGPoint(x: clip.bounds.minX, y: clip.bounds.minY - points))
        window.timeline.scrollView.reflectScrolledClipView(clip)
        window.layout()
    }

    /// The emoji cells the bar draws pressed, in its order.
    func pressedEmoji() -> [String] {
        window.timeline.hoverBar.cellButtons.compactMap { $0 as? HoverCellButton }.compactMap { button in
            if case .emoji(let key) = button.barCell, button.isPressedLook { key } else { nil }
        }
    }

    /// The item of the row under `point`.
    func rowItem(under point: CGPoint) -> TimelineItem? {
        window.rowViews().values.first { $0.convert($0.bounds, to: nil).contains(point) }?.item
    }

    /// The row view of `item`.
    func row(_ item: TimelineItem) -> TimelineRowView? {
        window.rowViews().values.first { $0.item?.id == item.id }
    }

    /// A row view's frame in window coordinates.
    func frame(of item: TimelineItem) -> CGRect {
        guard let row = row(item) else {
            return .null
        }
        return row.convert(row.bounds, to: nil)
    }

    func upperRowFrame() -> CGRect { frame(of: upper) }
    func lowerRowFrame() -> CGRect { frame(of: lower) }

    /// The line between the two rows.
    var line: CGFloat { lowerRowFrame().maxY }

    /// A point in the lower row, at its middle, clear of where its bar goes.
    var inLowerRowAwayFromBar: CGPoint {
        let row = lowerRowFrame()
        return CGPoint(x: row.midX, y: row.minY + 4)
    }

    /// The bar's frame in window coordinates.
    func barFrame() -> CGRect {
        let bar = window.timeline.hoverBar
        return bar.convert(bar.bounds, to: nil)
    }

    /// The frame of `cell`'s button in window coordinates.
    func cellFrame(_ cell: TimelineHoverBar.Cell) throws -> CGRect {
        let button = try #require(window.timeline.hoverBar.cellButtons.compactMap { $0 as? HoverCellButton }.first { $0.barCell == cell }, "no \(cell)")
        return button.convert(button.bounds, to: nil)
    }

    /// The bar cell the window's views hit at `point`, as a press there reaches it.
    func hitCell(at point: CGPoint) -> HoverCellButton? {
        guard let content = window.window.contentView else {
            return nil
        }
        // `hitTest` takes the point in the content view's superview, the window's frame view, whose origin is the window's.
        let local = content.convert(point, from: nil)
        guard let hit = content.hitTest(CGPoint(x: local.x + content.frame.minX, y: local.y + content.frame.minY)) else {
            return nil
        }
        return window.timeline.hoverBar.cellButtons.compactMap { $0 as? HoverCellButton }.first { hit === $0 || hit.isDescendant(of: $0) }
    }

    /// Which row the timeline hovers, which rows show their hover look and where the bar is, in words.
    func state() -> String {
        let timeline = window.timeline
        let looks = window.rowViews().sorted { $0.key < $1.key }.filter { $0.value.hovering }.compactMap { name($0.value.item?.id) }
        if timeline.hoverBar.isHidden, looks.isEmpty {
            return "none hovered"
        }
        let bar = timeline.hoverBar.isHidden ? "hidden" : name(timeline.hoveredItem) ?? "other"
        return "bar \(bar), look \(looks)"
    }

    var hoveredLower: String { "bar lower, look [\"lower\"]" }
    var hoveredUpper: String { "bar upper, look [\"upper\"]" }

    private func name(_ id: TimelineRowID?) -> String? {
        switch id {
        case upper.id: "upper"
        case lower.id: "lower"
        case nil: nil
        default: "other"
        }
    }

    func close() async {
        window.close()
        await window.store.release()
    }
}

/// A layout direction the tests run in.
enum LayoutDirection: CaseIterable, CustomStringConvertible {
    case leftToRight
    case rightToLeft

    var description: String {
        switch self {
        case .leftToRight: "left to right"
        case .rightToLeft: "right to left"
        }
    }
}

/// A pointer moved through a window in-process, as AppKit tracks it: at each point the views' tracking areas (the
/// `mouseEnteredAndExited` ones of every shown view, each over its rect or, with `inVisibleRect`, its visible rect) are
/// measured (clipped to what shows of the view), and each owner whose area the pointer left gets `mouseExited` and each whose area it entered gets
/// `mouseEntered`, with the point as the event's location, exits and enters in `order`. Nothing reaches the screen or the
/// real pointer.
@MainActor
final class PointerPath {
    let window: NSWindow
    let order: HoverBarReachTests.Order
    /// The owners whose area holds the pointer.
    private var inside: Set<ObjectIdentifier> = []

    init(window: NSWindow, order: HoverBarReachTests.Order) {
        self.window = window
        self.order = order
    }

    /// Moves the pointer to `point` (window coordinates).
    func move(to point: CGPoint) {
        let areas = trackedViews()
        let now = Set(areas.filter { $0.rect.contains(point) }.map { ObjectIdentifier($0.owner) })
        let exited = areas.filter { inside.contains(ObjectIdentifier($0.owner)) && !now.contains(ObjectIdentifier($0.owner)) }
        let entered = areas.filter { !inside.contains(ObjectIdentifier($0.owner)) && now.contains(ObjectIdentifier($0.owner)) }
        inside = now
        let exits = {
            for area in exited {
                if let event = self.event(.mouseExited, at: point) {
                    area.owner.mouseExited(with: event)
                }
            }
        }
        let enters = {
            for area in entered {
                if let event = self.event(.mouseEntered, at: point) {
                    area.owner.mouseEntered(with: event)
                }
            }
        }
        switch order {
        case .exitsFirst:
            exits()
            enters()
        case .entersFirst:
            enters()
            exits()
        }
        window.layoutIfNeeded()
    }

    /// Every shown view's enter and exit tracking area, as AppKit measures it now.
    private func trackedViews() -> [(owner: NSResponder, rect: CGRect)] {
        guard let content = window.contentView else {
            return []
        }
        var found: [(owner: NSResponder, rect: CGRect)] = []
        func visit(_ view: NSView) {
            guard !view.isHidden else {
                return
            }
            view.updateTrackingAreas()
            for area in view.trackingAreas where area.options.contains(.mouseEnteredAndExited) {
                guard let owner = area.owner as? NSResponder else {
                    continue
                }
                // A window that never showed reports every view's visible rect as the window's, so the part shown is
                // measured here: the area clipped by its scroll view's clip view and the window's content.
                var rect = view.convert(area.options.contains(.inVisibleRect) ? view.bounds : area.rect, to: nil)
                if let clip = view.enclosingScrollView?.contentView {
                    rect = rect.intersection(clip.convert(clip.bounds, to: nil))
                }
                rect = rect.intersection(content.convert(content.bounds, to: nil))
                if !rect.isEmpty {
                    found.append((owner, rect))
                }
            }
            view.subviews.forEach(visit)
        }
        visit(content)
        return found
    }

    /// An event at `point` for `type`'s handler.
    private func event(_ type: NSEvent.EventType, at point: CGPoint) -> NSEvent? {
        // A mouse-moved event carries the location the handlers read; an enter-exit event's constructor takes a raw
        // pointer of user data.
        let event = NSEvent.mouseEvent(
            with: .mouseMoved, location: point, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0,
            clickCount: 0, pressure: 0)
        if event == nil {
            Issue.record("no \(type) event at \(point)")
        }
        return event
    }
}
