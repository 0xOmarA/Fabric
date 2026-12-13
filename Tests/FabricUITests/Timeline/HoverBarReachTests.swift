import AppKit
import FabricComponents
import FabricCore
import FabricPresentation
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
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
    /// The near edge can be the last part reached on a shallow diagonal. Crossing the line
    /// a few pixels before it must not move the target to the preceding message.
    @Test(arguments: PointerPath.Order.allCases, [LayoutDirection.leftToRight, .rightToLeft])
    func aimingAcrossTheRowLineReachesTheIntendedMessage(order: PointerPath.Order, direction: LayoutDirection) async throws {
        // Arrange
        let scene = try await HoverScene.make(direction: direction)
        let pointer = PointerPath(window: scene.window.window, order: order)
        pointer.move(to: scene.inLowerRowAwayFromBar)
        let bar = scene.barFrame()
        let edge = direction == .leftToRight ? bar.minX : bar.maxX
        let sign: CGFloat = direction == .leftToRight ? 1 : -1

        // Act
        pointer.move(to: CGPoint(x: edge - sign * 75, y: scene.line - 3))
        pointer.move(to: CGPoint(x: edge - sign * 41, y: scene.line + 1))
        let crossing = scene.state()
        pointer.move(to: CGPoint(x: edge - sign * 8, y: scene.line + 4))
        pointer.move(to: CGPoint(x: edge + sign * 15, y: scene.line + 6))
        let destination = scene.state()
        let reply = try scene.cellFrame(.reply)
        let point = CGPoint(x: reply.midX, y: scene.line + 6)
        pointer.move(to: point)
        _ = pointer.press(at: point)
        let action = scene.window.actions.performed.last
        await scene.close()

        // Assert
        #expect(crossing == scene.hoveredLower)
        #expect(destination == scene.hoveredLower)
        #expect(action == PerformedAction(action: .reply, row: scene.lower.id))
    }

    @Test(arguments: ["stop", "reverse", "vertical"])
    func theBarDoesNotTrapThePointerWhenMovingToAnotherMessage(_ path: String) async throws {
        // Arrange
        let scene = try await HoverScene.make(direction: .leftToRight)
        let pointer = PointerPath(window: scene.window.window)
        pointer.move(to: scene.inLowerRowAwayFromBar)
        let x = scene.barFrame().minX - 60

        // Act
        pointer.move(to: CGPoint(x: x, y: scene.line - 3))
        if path == "vertical" {
            pointer.move(to: CGPoint(x: x, y: scene.line + 2))
        } else {
            pointer.move(to: CGPoint(x: x + 30, y: scene.line + 2))
            #expect(scene.state() == scene.hoveredLower)
            if path == "stop" {
                await scene.window.endLinger { scene.state() == scene.hoveredUpper }
            } else {
                pointer.move(to: CGPoint(x: x + 15, y: scene.line + 3))
            }
        }
        let state = scene.state()
        await scene.close()

        // Assert
        #expect(state == scene.hoveredUpper)
    }

    @Test func unrelatedTrackingAreaChangesCannotTakeTheHover() async throws {
        // Arrange
        let scene = try await HoverScene.make(direction: .leftToRight)
        let pointer = PointerPath(window: scene.window.window)
        pointer.move(to: scene.inLowerRowAwayFromBar)
        let bar = scene.barFrame()
        let timeline = scene.window.timeline
        let above = CGPoint(x: bar.minX - 42, y: scene.line + 4)

        // Act
        let entry = timeline.pointerPlace(at: above, crossing: .enteredBar)
        let staleRow = timeline.pointerPlace(at: above, crossing: .entered(try #require(scene.row(scene.lower))))
        let exit = timeline.pointerPlace(at: CGPoint(x: bar.midX, y: scene.line + 4), crossing: .leftBar)
        await scene.close()

        // Assert
        #expect(entry == .row(scene.upper.id))
        #expect(staleRow == .row(scene.upper.id))
        #expect(exit == .bar)
    }

    /// At minimum transcript width, with a long sentence of the row above under the bar's place, the bar is still the whole
    /// bar at the trailing edge, over that sentence as Slack's is (the owner's report of 2026-11-24: one bar for every
    /// message); before, it shrank to More alone and moved aside to clear the text.
    @Test(arguments: [LayoutDirection.leftToRight, .rightToLeft])
    func aNarrowTranscriptKeepsTheWholeBarAtTheTrailingEdge(direction: LayoutDirection) async throws {
        // Arrange
        let content = #"{"msgtype":"m.text","body":"The preceding message is still fully legible."}"#
        let scene = try await HoverScene.make(direction: direction, contents: [0: content], width: 456)
        let upper = try #require(scene.row(scene.upper))
        let lower = try #require(scene.row(scene.lower))
        let ink = [upper, lower].flatMap { row in row.textFrames.map { row.convert($0, to: nil) } }
        let timeline = scene.window.timeline
        let wanted = HoverBarCells.cells(for: scene.lower, context: timeline.rowContext, recents: timeline.environment.reactions.list)
        let width = TimelineHoverBar.width(of: wanted.cells)
        let inset = FabricMetric[.hoverBarInset]
        let viewport = timeline.view.convert(timeline.view.bounds, to: nil)
        let x = direction == .rightToLeft ? viewport.minX + inset : viewport.maxX - inset - width
        let preferred = CGRect(x: x, y: scene.line + FabricMetric[.hoverBarRise] - TimelineHoverBar.height, width: width, height: TimelineHoverBar.height)

        // Act
        let pointer = PointerPath(window: scene.window.window)
        pointer.move(to: scene.inLowerRowAwayFromBar)
        let frame = scene.barFrame()
        let isHidden = timeline.hoverBar.isHidden
        let cells = timeline.hoverBar.cells
        await scene.close()

        // Assert
        #expect(ink.contains { preferred.intersects($0) }, "preferred \(preferred), message ink \(ink)")
        #expect(!isHidden)
        #expect(frame == preferred, "placed \(frame), wanted \(preferred)")
        #expect(cells == wanted.cells)
    }

    /// The pointer goes from the hovered row into the bar's lower half, across the line between the rows into its upper
    /// half, over the row before: the bar stays where it was, its row keeps its hover look and the row under the bar takes
    /// none. Every cell is hit over its full height, its part over the row before included, and a press on the Reply cell
    /// at its top acts on the bar's message.
    @Test(arguments: PointerPath.Order.allCases, [LayoutDirection.leftToRight, .rightToLeft])
    func barStaysAcrossTheRowLineAndItsTopHalfActsOnItsMessage(order: PointerPath.Order, direction: LayoutDirection) async throws {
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
            for y in [frame.minY + 1, frame.maxY - 1] where scene.hitCell(at: CGPoint(x: frame.midX, y: y)) != cell {
                missed.append("\(cell) at \(y)")
            }
        }
        let target = try #require(pointer.press(at: CGPoint(x: x, y: cell.maxY - 1)) as? IconButtonView, "\(seen)")
        let barAfter = scene.barFrame()
        let performed = scene.window.actions.performed
        await scene.close()

        // Assert
        let expected = scene.hoveredLower
        #expect(seen.allSatisfy { $0.hasSuffix(expected) }, "\(seen)")
        #expect(barAfter == bar, "bar moved from \(bar) to \(barAfter)")
        #expect(cell.maxY > line + 8, "the cell reaches over the row above: \(cell), line \(line)")
        #expect(missed.isEmpty, "\(missed)")
        #expect(scene.window.timeline.hoverBar.cell(of: target) == .reply)
        #expect(target.isEnabled, "Reply is disabled: the room's power rules were not read when the walk began")
        #expect(performed.last == PerformedAction(action: .reply, row: scene.lower.id), "\(performed)")
    }

    /// Leaving the bar upward, over the row before, hands that row the hover at once and the bar moves above it.
    @Test(arguments: PointerPath.Order.allCases, [LayoutDirection.leftToRight, .rightToLeft])
    func leavingTheBarUpwardHoversTheRowAbove(order: PointerPath.Order, direction: LayoutDirection) async throws {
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
    @Test(arguments: PointerPath.Order.allCases, [LayoutDirection.leftToRight, .rightToLeft])
    func leavingTheBarSidewaysFollowsWhatIsUnderThePointer(order: PointerPath.Order, direction: LayoutDirection) async throws {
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
        let lingering = scene.state()
        await scene.window.endLinger { scene.window.timeline.hoverBar.isHidden }
        let gone = (scene.state(), scene.window.timeline.hoverBar.isHidden)
        await scene.close()

        // Assert
        #expect(besideOwnRow.0 == scene.hoveredLower && besideOwnRow.1 == bar, "\(besideOwnRow)")
        #expect(overRowAbove.0 == scene.hoveredLower && overRowAbove.1 == bar, "in the bar over the row above: \(overRowAbove)")
        #expect(besideRowAbove == scene.hoveredUpper, "\(besideRowAbove)")
        #expect(lingering == scene.hoveredUpper)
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

    /// The scene in `direction` with `messages` messages, the account's `ownReaction` on the first when given, a thread
    /// reply to message `threadOn` when given (so it draws its replies bar), the messages of `contents` with that event
    /// content in place of their plain text, and the rows laid out at `width`.
    static func make(direction: LayoutDirection, messages: Int = 2, ownReaction: String? = nil, threadOn: Int? = nil, contents: [Int: String] = [:], width: CGFloat = TimelineWindow.size.width) async throws -> HoverScene {
        let store = try await ListsStore.make()
        let room = try RoomId("!reach:example.org")
        try await store.join(room, name: "Reach", members: [ListsStore.alice, ListsStore.bob])
        try await store.sync(
            (0..<messages).map { index in
                let sender = index.isMultiple(of: 2) ? ListsStore.alice : ListsStore.bob
                let at = 1_699_950_000_000 + Int64(index) * 400_000
                guard let content = contents[index] else {
                    return ListsMessage("$m\(index)", in: room, from: sender, body: "message \(index)", at: at)
                }
                return ListsMessage("$m\(index)", in: room, from: sender, type: "m.room.message", content: content, at: at)
            }
                + (ownReaction.map { key in
                    [
                        ListsMessage(
                            "$own", in: room, from: ListsStore.me, type: "m.reaction",
                            content: #"{"m.relates_to":{"rel_type":"m.annotation","event_id":"$m0","key":"\#(key)"}}"#, at: 1_699_950_000_000 + Int64(messages) * 400_000)
                    ]
                } ?? [])
                + (threadOn.map { root in
                    [
                        ListsMessage(
                            "$reply", in: room, from: ListsStore.bob, type: "m.room.message",
                            content: #"{"msgtype":"m.text","body":"in thread","m.relates_to":{"rel_type":"m.thread","event_id":"$m\#(root)","is_falling_back":true,"m.in_reply_to":{"event_id":"$m\#(root)"}}}"#,
                            at: 1_699_950_000_000 + Int64(messages) * 400_000 + 1000)
                    ]
                } ?? []))
        let window = TimelineWindow(store: store, manualMotion: true)
        window.timeline.environment.reactions.oneClick = true
        if width != TimelineWindow.size.width {
            window.window.setContentSize(NSSize(width: width, height: TimelineWindow.size.height))
        }
        window.timeline.view.userInterfaceLayoutDirection = direction == .rightToLeft ? .rightToLeft : .leftToRight
        _ = await window.show(room)
        // The rows can show before the room's power rules are read; until they are, whether the account may send is
        // unknown and the bar's Reply and Reply in Thread show disabled, so a press on them acts on nothing. Under load
        // the rules came after the walk began (one run of three, 2026-11-15), so the scene waits for them.
        await window.run { HoverBarCells.sendPermission(window.timeline.rowContext) == .allowed }
        window.layout()
        let items = window.timeline.displayed
        let rows = window.rowViews()
        let middle = CGPoint(x: width / 2, y: TimelineWindow.size.height / 2)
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
        window.timeline.hoverBar.cells.compactMap { cell in
            if case .emoji(let key) = cell, window.timeline.hoverBar.button(for: cell)?.isOn == true { key } else { nil }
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
        let button = try #require(window.timeline.hoverBar.button(for: cell), "no \(cell)")
        return button.convert(button.bounds, to: nil)
    }

    /// The bar cell the window's views hit at `point`, as a press there reaches it.
    func hitCell(at point: CGPoint) -> TimelineHoverBar.Cell? {
        guard let hit = PointerPath(window: window.window).view(at: point) else {
            return nil
        }
        return window.timeline.hoverBar.cell(of: hit)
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
