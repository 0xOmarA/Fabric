import AppKit
import FabricCore
import FabricPresentation
import FabricSync
import FabricTextLayout
import FabricTestScratchTesting
import Testing

@testable import FabricUI

/// A link in a message's text underlines while the pointer is on it and shows the pointing hand, as Slack's does (DESIGN
/// C41); when the pointer leaves, both go. Each test lays out real messages in the timeline window (flipped, as the app's
/// is), moves the pointer through it with real pointer events (`PointerPath`), and reads what the text draws: the
/// underline it declares and the pixels it renders under the link. Only the link under the pointer lights, the whole of
/// it when it wraps, none while a drag selects text, and after a scroll under a resting pointer the link now under it.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct LinkUnderlineTests {
    /// Two links in one message, plain words before, between and after them.
    static let twoLinks = twoLinks(0)

    /// Two links in one message whose addresses name message `index`, so each message's links are its own.
    static func twoLinks(_ index: Int) -> String {
        #"{"msgtype":"m.text","body":"see first and second","format":"org.matrix.custom.html","formatted_body":"see <a href='https://first.example.org/\#(index)'>the first link</a> and then <a href='https://second.example.org/\#(index)'>the second link</a> too"}"#
    }
    /// One link long enough to wrap over several lines.
    static let longLink =
        #"{"msgtype":"m.text","body":"long","format":"org.matrix.custom.html","formatted_body":"read <a href='https://example.org/long'>a long link whose words run on and on across the text column until it has wrapped onto several lines of the message so that it ends low</a> please"}"#

    /// The pointer moves from plain words onto the first link and off it again, then out of the message: on the link the
    /// link is underlined (declared and drawn under its words) and the pointer is the hand; on the plain words and outside
    /// the message nothing is underlined, the pixels under the link are as they were before, and the pointer is the arrow.
    @Test func aLinkUnderlinesUnderThePointerAndNotOnceItLeaves() async throws {
        // Arrange
        let scene = try await LinkScene.make(contents: [1: Self.twoLinks])
        let text = try scene.text(of: 1)
        var shapes: [PointerShape] = []
        text.pointerCursor.show = { shapes.append($0) }
        let links = scene.links(in: text)
        let first = try #require(links.first)
        let plain = try scene.plainPoint(in: text)
        let outside = scene.outside(text)
        let pointer = PointerPath(window: scene.window.window)
        pointer.move(to: plain)
        let atRest = scene.pixels(of: text)

        // Act
        pointer.move(to: first.center)
        let onLink = (link: text.underlinedLink, frames: text.underlineFrames, pixels: scene.pixels(of: text))
        pointer.move(to: plain)
        let onPlain = (link: text.underlinedLink, pixels: scene.pixels(of: text))
        pointer.move(to: first.center)
        pointer.move(to: outside)
        let gone = (link: text.underlinedLink, pixels: scene.pixels(of: text))
        await scene.close()

        // Assert
        #expect(onLink.link == first.target)
        #expect(onLink.frames.count == 1)
        let strip = try #require(onLink.frames.first)
        #expect(
            LinkScene.drawsOnly([strip], between: onLink.pixels, and: atRest),
            "the underline is drawn under the link and nothing else changes: \(LinkScene.changes(onLink.pixels, atRest).prefix(8)) for \(strip)")
        #expect(onPlain.link == nil)
        #expect(LinkScene.changes(onPlain.pixels, atRest).isEmpty, "no underline once the pointer is on plain words")
        #expect(gone.link == nil)
        #expect(LinkScene.changes(gone.pixels, atRest).isEmpty, "no underline once the pointer left the message")
        #expect(shapes == [.arrow, .pointingHand, .arrow, .pointingHand, .arrow], "\(shapes)")
    }

    /// The pointer moves from the first link to the second in the same message and back, and then onto a link of another
    /// message: at every point exactly the link under the pointer is underlined, never the other, and the pixels under
    /// the link not hovered stay as at rest.
    @Test func twoLinksLightOneAtATime() async throws {
        // Arrange
        let scene = try await LinkScene.make(contents: [1: Self.twoLinks(1), 3: Self.twoLinks(3)])
        let text = try scene.text(of: 1)
        let other = try scene.text(of: 3)
        let links = scene.links(in: text)
        try #require(links.count == 2)
        let otherLink = try #require(scene.links(in: other).last)
        let pointer = PointerPath(window: scene.window.window)
        pointer.move(to: try scene.plainPoint(in: text))
        let atRest = scene.pixels(of: text)
        pointer.move(to: links[1].center)
        let secondStrip = try #require(text.underlineFrames.first)
        pointer.move(to: links[0].center)
        let firstStrip = try #require(text.underlineFrames.first)

        // Act
        var seen: [[RegionTarget?]] = []
        var drawn: [(first: Bool, second: Bool)] = []
        for link in [links[0], links[1], links[0]] {
            pointer.move(to: link.center)
            seen.append([text.underlinedLink, other.underlinedLink])
            let pixels = scene.pixels(of: text)
            drawn.append((LinkScene.drawsOnly([firstStrip], between: pixels, and: atRest), LinkScene.drawsOnly([secondStrip], between: pixels, and: atRest)))
        }
        pointer.move(to: otherLink.center)
        let acrossMessages = [text.underlinedLink, other.underlinedLink]
        await scene.close()

        // Assert
        #expect(seen == [[links[0].target, nil], [links[1].target, nil], [links[0].target, nil]], "\(seen)")
        #expect(drawn.map { [$0.first, $0.second] } == [[true, false], [false, true], [true, false]], "\(drawn)")
        #expect(acrossMessages == [nil, otherLink.target], "\(acrossMessages)")
    }

    /// The pointer is on the last line of a link that wraps over several lines: every line of the link is underlined,
    /// the first line's pixels included, and the hand shows there.
    @Test func aWrappedLinkUnderlinesOnEveryLine() async throws {
        // Arrange
        let scene = try await LinkScene.make(contents: [1: Self.longLink])
        let text = try scene.text(of: 1)
        let link = try #require(scene.links(in: text).first)
        try #require(link.rects.count >= 2, "the link wraps: \(link.rects)")
        let pointer = PointerPath(window: scene.window.window)
        pointer.move(to: scene.outside(text))
        let atRest = scene.pixels(of: text)
        let last = try #require(link.rects.last)

        // Act
        pointer.move(to: CGPoint(x: last.midX, y: last.midY))
        let underlined = text.underlinedLink
        let frames = text.underlineFrames
        let pixels = scene.pixels(of: text)
        let shape = text.cursor(at: CGPoint(x: last.midX, y: last.midY))
        await scene.close()

        // Assert
        #expect(underlined == link.target)
        #expect(frames.count == link.rects.count, "\(frames) for \(link.rects)")
        #expect(LinkScene.drawsOnly(frames, between: pixels, and: atRest), "every line's underline is drawn: \(LinkScene.changes(pixels, atRest).prefix(8)) for \(frames)")
        #expect(shape == .pointingHand)
    }

    /// A drag that selects text from plain words across a link underlines nothing while it lasts, however the pointer
    /// moves or the rows move under it; when the button comes up on the link, the link under the pointer underlines.
    @Test func noUnderlineWhileADragSelectsText() async throws {
        // Arrange
        let scene = try await LinkScene.make(contents: [1: Self.twoLinks])
        let text = try scene.text(of: 1)
        let link = try #require(scene.links(in: text).first)
        let start = try scene.plainPoint(in: text)
        let pointer = PointerPath(window: scene.window.window)
        pointer.move(to: start)
        scene.window.timeline.pointerSource = { link.center }

        // Act
        text.mouseDown(with: try scene.event(.leftMouseDown, at: start))
        text.mouseDragged(with: try scene.event(.leftMouseDragged, at: link.center))
        pointer.move(to: link.center)
        scene.scroll(by: 1)
        let whileDragging = (link: text.underlinedLink, selected: text.selectedRange != nil)
        text.mouseUp(with: try scene.event(.leftMouseUp, at: link.center))
        let afterDrag = text.underlinedLink
        await scene.close()

        // Assert
        #expect(whileDragging.selected)
        #expect(whileDragging.link == nil)
        #expect(afterDrag == link.target)
    }

    /// The pointer rests on a link while the list scrolls under it, a little at a time: after each step the one link
    /// underlined in the whole transcript is the link now under the pointer, if any, and no other text shows one, so a
    /// link the rows carried away from the pointer is no longer underlined.
    @Test func afterAScrollTheLinkUnderThePointerIsTheOneUnderlined() async throws {
        // Arrange
        let contents = Dictionary(uniqueKeysWithValues: (0..<40).map { ($0, Self.twoLinks($0)) })
        let scene = try await LinkScene.make(messages: 40, contents: contents)
        let middle = try #require(scene.textNearMiddle())
        let resting = try #require(scene.links(in: middle).first).center
        let pointer = PointerPath(window: scene.window.window)
        pointer.move(to: resting)
        scene.window.timeline.pointerSource = { resting }
        let before = scene.underlined()

        // Act
        var steps: [(underlined: [RegionTarget], expected: [RegionTarget])] = []
        for _ in 0..<24 {
            scene.scroll(by: 5)
            steps.append((scene.underlined().map(\.target), scene.linkUnder(resting).map { [$0] } ?? []))
        }
        await scene.close()

        // Assert
        #expect(before.count == 1)
        #expect(steps.contains { $0.expected.isEmpty }, "some step leaves no link under the pointer")
        #expect(steps.contains { !$0.expected.isEmpty && $0.expected != before.map(\.target) }, "some step brings another link under it")
        #expect(steps.allSatisfy { $0.underlined == $0.expected }, "\(steps.map { ($0.underlined, $0.expected) })")
    }

    /// Moving the pointer over a 200-message transcript, across plain words, links of several messages and the gaps
    /// between, lays out no text: no typesetting, no row measured or prepared, whatever the underline does; and a move
    /// within one message costs at most two window hit tests (the row's hover, and the text's only on a link).
    @Test func pointerMovesLayOutNoText() async throws {
        // Arrange
        let work = LayoutWorkCounts()
        let contents = Dictionary(uniqueKeysWithValues: stride(from: 0, to: 200, by: 2).map { ($0, Self.twoLinks($0)) })
        let scene = try await LinkScene.make(messages: 200, contents: contents, meter: work)
        let texts = scene.window.rowViews().values.map(\.textView).filter { !scene.links(in: $0).isEmpty }
        let clip = scene.window.timeline.scrollView.contentView
        let shown = clip.convert(clip.bounds, to: nil).insetBy(dx: 0, dy: 4)
        let points = texts.flatMap { text in
            (scene.links(in: text).map(\.center) + [try? scene.plainPoint(in: text)].compactMap { $0 }).filter(shown.contains).map { (text, $0) }
        }
        let pointer = PointerPath(window: scene.window.window)
        pointer.move(to: try #require(points.first).1)
        let before = work.snapshot

        // Act
        var hitTests: [Int] = []
        var lit = 0
        var previous: MessageTextView?
        for (text, point) in points + points.reversed() {
            HoverWork.reset()
            pointer.move(to: point)
            if text === previous {
                hitTests.append(HoverWork.hitTests)
            }
            previous = text
            lit += scene.underlined().isEmpty ? 0 : 1
        }
        let spent = work.snapshot.since(before)
        await scene.close()

        // Assert
        #expect(points.count >= 6, "\(points.count) points")
        #expect(lit > 0)
        #expect(LayoutWork.allCases.allSatisfy { spent.count(of: $0) == 0 }, "layout work during pointer moves: \(LayoutWork.allCases.map { ($0, spent.count(of: $0)) })")
        #expect(!hitTests.isEmpty && hitTests.allSatisfy { $0 <= 2 }, "hit tests per move within one message: \(hitTests)")
    }

    /// Hovering a link changes nothing VoiceOver reads and asks for nothing: the message's link elements keep their
    /// labels and stay enabled, and no action reaches the app.
    @Test func hoverChangesNothingVoiceOverReadsAndSendsNothing() async throws {
        // Arrange
        let scene = try await LinkScene.make(contents: [1: Self.twoLinks])
        let text = try scene.text(of: 1)
        let row = try #require(scene.window.rowViews().values.first { $0.textView === text })
        let read = { text.regionElements(parent: row).map { [$0.accessibilityLabel() ?? "", "\($0.isAccessibilityEnabled())", "\($0.accessibilityRole()?.rawValue ?? "")"] } }
        let before = read()
        let pointer = PointerPath(window: scene.window.window)

        // Act
        for link in scene.links(in: text) {
            pointer.move(to: link.center)
        }
        let during = read()
        let actions = scene.window.actions.performed.count
        await scene.close()

        // Assert
        #expect(!before.isEmpty)
        #expect(during == before)
        #expect(before.allSatisfy { $0[1] == "true" })
        #expect(actions == 0)
    }
}

/// A timeline window of messages from two people taking turns, some with rich content, laid out.
@MainActor
struct LinkScene {
    let window: TimelineWindow

    /// The scene with `messages` messages, those of `contents` with that event content, its text layout counted on
    /// `meter`.
    static func make(messages: Int = 4, contents: [Int: String], meter: any LayoutWorkMeter = UnmeteredLayout()) async throws -> LinkScene {
        let store = try await ListsStore.make()
        let room = try RoomId("!links:example.org")
        try await store.join(room, name: "Links", members: [ListsStore.alice, ListsStore.bob])
        try await store.sync(
            (0..<messages).map { index in
                let sender = index.isMultiple(of: 2) ? ListsStore.alice : ListsStore.bob
                let at = 1_699_950_000_000 + Int64(index) * 400_000
                guard let content = contents[index] else {
                    return ListsMessage("$m\(index)", in: room, from: sender, body: "message \(index)", at: at)
                }
                return ListsMessage("$m\(index)", in: room, from: sender, type: "m.room.message", content: content, at: at)
            })
        let window = TimelineWindow(store: store, meter: meter)
        _ = await window.show(room)
        window.layout()
        return LinkScene(window: window)
    }

    /// One link's target, its rectangles in window coordinates and the middle of its first.
    struct Link {
        let target: RegionTarget
        let rects: [CGRect]
        var center: CGPoint {
            CGPoint(x: rects[0].midX, y: rects[0].midY)
        }
    }

    /// The message text of message `index` (`$m<index>`).
    func text(of index: Int) throws -> MessageTextView {
        let id = TimelineRowID.item(.event(try EventId("$m\(index)")))
        return try #require(window.rowViews().values.first { $0.item?.id == id }?.textView, "message \(index) is loaded")
    }

    /// The message text whose row holds the middle of the transcript.
    func textNearMiddle() -> MessageTextView? {
        let clip = window.timeline.scrollView.contentView
        let shown = clip.convert(clip.bounds, to: nil)
        let middle = CGPoint(x: shown.midX, y: shown.midY)
        return window.rowViews().values.first { $0.convert($0.bounds, to: nil).contains(middle) && !links(in: $0.textView).isEmpty }?.textView
    }

    /// The links of `text`, in its order, framed in window coordinates.
    func links(in text: MessageTextView) -> [Link] {
        text.regionFrames.compactMap { region in
            guard case .link = region.target else {
                return nil
            }
            return Link(target: region.target, rects: region.rects.map { text.convert($0, to: nil) })
        }
    }

    /// A point on `text`'s first line clear of every region: the plain word before its first link.
    func plainPoint(in text: MessageTextView) throws -> CGPoint {
        let line = try #require(text.lineFrames.first)
        let regions = text.regionFrames.flatMap(\.rects)
        let x = try #require(stride(from: line.minX + 2, to: line.maxX - 2, by: 2).first { x in !regions.contains { $0.insetBy(dx: -2, dy: 0).contains(CGPoint(x: x, y: line.midY)) } })
        return text.convert(CGPoint(x: x, y: line.midY), to: nil)
    }

    /// A point in the window outside `text`, beside the row it is in (the gutter where the avatar sits).
    func outside(_ text: MessageTextView) -> CGPoint {
        let frame = text.convert(text.bounds, to: nil)
        return CGPoint(x: max(frame.minX - 30, 4), y: frame.midY)
    }

    /// Every loaded message text that shows a link underlined, with the link.
    func underlined() -> [(text: MessageTextView, target: RegionTarget)] {
        window.rowViews().values.compactMap { row in row.textView.underlinedLink.map { (row.textView, $0) } }
    }

    /// The link under `point` (window coordinates) by the shown layout, if any, where a click there would reach it.
    func linkUnder(_ point: CGPoint) -> RegionTarget? {
        let clip = window.timeline.scrollView.contentView
        guard clip.convert(clip.bounds, to: nil).contains(point) else {
            return nil
        }
        for row in window.rowViews().values {
            let text = row.textView
            if let link = links(in: text).first(where: { $0.rects.contains { $0.contains(point) } }), text.receivesClick(at: point) {
                return link.target
            }
        }
        return nil
    }

    /// Scrolls the list `points` towards older messages, the pointer staying where it is.
    func scroll(by points: CGFloat) {
        let clip = window.timeline.scrollView.contentView
        clip.scroll(to: CGPoint(x: clip.bounds.minX, y: clip.bounds.minY - points))
        window.timeline.scrollView.reflectScrolledClipView(clip)
        window.layout()
    }

    /// A mouse event of `type` at `point` (window coordinates).
    func event(_ type: NSEvent.EventType, at point: CGPoint) throws -> NSEvent {
        try #require(
            NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: [], timestamp: 0, windowNumber: window.window.windowNumber, context: nil, eventNumber: 0,
                clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1))
    }

    /// What `text` draws now, as pixels, with the scale from points to pixels.
    func pixels(of text: MessageTextView) -> Rendered {
        let rep = text.bitmapImageRepForCachingDisplay(in: text.bounds) ?? NSBitmapImageRep()
        text.cacheDisplay(in: text.bounds, to: rep)
        return Rendered(rep: rep, scale: text.bounds.width > 0 ? CGFloat(rep.pixelsWide) / text.bounds.width : 1, origin: text.bounds.origin)
    }

    /// A rendering of a text: its pixels, pixels per point, and the point of the view's bounds its first pixel shows
    /// (the bounds of a message's text need not start at zero).
    struct Rendered {
        let rep: NSBitmapImageRep
        let scale: CGFloat
        let origin: CGPoint
    }

    /// The rows of pixels where `a` and `b` differ, each with the leftmost and rightmost point that differs on it, in the
    /// text's coordinates (flipped, as the bitmap's rows run from the top): where a change was drawn.
    static func changes(_ a: Rendered, _ b: Rendered) -> [(row: CGFloat, minX: CGFloat, maxX: CGFloat)] {
        var found: [(row: CGFloat, minX: CGFloat, maxX: CGFloat)] = []
        for y in 0..<min(a.rep.pixelsHigh, b.rep.pixelsHigh) {
            var xs: [Int] = []
            for x in 0..<min(a.rep.pixelsWide, b.rep.pixelsWide) {
                guard let p = a.rep.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB), let q = b.rep.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else {
                    continue
                }
                if abs(p.redComponent - q.redComponent) + abs(p.greenComponent - q.greenComponent) + abs(p.blueComponent - q.blueComponent) > 0.15 {
                    xs.append(x)
                }
            }
            if let first = xs.first, let last = xs.last {
                found.append((a.origin.y + CGFloat(y) / a.scale, a.origin.x + CGFloat(first) / a.scale, a.origin.x + CGFloat(last + 1) / a.scale))
            }
        }
        return found
    }

    /// Whether what changed between `a` and `b` is an underline under each of `strips` and nothing else: every changed
    /// row lies within a point of a strip's height and inside its width, and every strip has a changed row.
    static func drawsOnly(_ strips: [CGRect], between a: Rendered, and b: Rendered) -> Bool {
        let changed = changes(a, b)
        let near = { (row: (row: CGFloat, minX: CGFloat, maxX: CGFloat), strip: CGRect) in
            abs(row.row - strip.midY) <= strip.height / 2 + 1
        }
        let inside = changed.allSatisfy { row in strips.contains { strip in near(row, strip) && row.minX >= strip.minX - 1 && row.maxX <= strip.maxX + 1 } }
        let each = strips.allSatisfy { strip in changed.contains { near($0, strip) } }
        return !changed.isEmpty && inside && each
    }

    func close() async {
        window.close()
        await window.store.release()
    }
}
