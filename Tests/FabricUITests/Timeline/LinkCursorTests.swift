import AppKit
import FabricCore
import FabricMedia
import FabricPresentation
import FabricRichText
import FabricTextLayout
import FabricTestScratchTesting
import Testing

@testable import FabricUI

/// The pointing hand over what a click opens, as Slack shows it: a message's links, mention pills and room pills, and a
/// link preview card; the arrow over plain text. The hand follows the rule of the hover: only where a click would reach
/// the link, so not under the Delete modal's scrim nor under the next message's hover bar rising over the text. The
/// pointer driver cannot show cursors, so each view's declared shape for a point is read, and the shapes it sets as the
/// pointer moves are recorded in place of the system cursor.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct LinkCursorTests {
    /// A message whose text holds a mention pill, a room pill and then one long link that wraps over every line after.
    static let rich =
        #"{"msgtype":"m.text","body":"Bob #room long link","format":"org.matrix.custom.html","formatted_body":"<a href='https://matrix.to/#/@bob:example.org'>Bob</a> and <a href='https://matrix.to/#/#room:example.org'>#room</a> then <a href='https://example.org/long'>a long link whose words run on and on across the text column until it has wrapped onto several lines of the message so that its last line lies at the bottom</a>"}"#

    /// Changing conversations or scrolling can move the document below a resting pointer.
    /// Passive light follows the new target without covering the conversation.
    @Test func aStationaryPointerDoesNotAskForAPreview() async throws {
        let scene = try await HoverScene.make(direction: .leftToRight, contents: [0: Self.rich])
        let row = try #require(scene.row(scene.upper))
        let name = row.senderNameTarget
        let text = row.textView
        let pointer = PointerPath(window: scene.window.window)
        var people: [UserId] = []
        var mentions: [MentionTarget] = []
        name.onRest = { _, person, _ in if let person { people.append(person) } }
        text.onMentionHover = { _, mention in if let mention { mentions.append(mention.target) } }

        let sender = name.convert(CGPoint(x: name.bounds.midX, y: name.bounds.midY), to: nil)
        name.pointerIsAt(sender)
        #expect(name.isHovered && people.isEmpty)
        pointer.move(to: sender)
        #expect(people.first == name.sender && !people.isEmpty)

        let pill = try #require(text.regionFrames.first?.rects.first)
        let point = text.convert(CGPoint(x: pill.midX, y: pill.midY), to: nil)
        text.pointerIsAt(point)
        #expect(text.underlinedLink != nil && mentions.isEmpty)
        pointer.move(to: point)
        #expect(mentions.count == 1)
        await scene.close()
    }

    /// Over each link and pill the text declares the hand, over plain text the arrow; under the Delete modal's scrim
    /// every point declares the arrow; and the shapes set while the pointer walks plain text, a pill, the link and plain
    /// text again are the arrow, the hand and the arrow, set once each.
    @Test func handOverLinksAndPillsWhereAClickWouldReachThem() async throws {
        let scene = try await HoverScene.make(direction: .leftToRight, contents: [0: Self.rich])
        let text = try #require(scene.row(scene.upper)).textView
        var shapes: [PointerShape] = []
        text.pointerCursor.show = { shapes.append($0) }
        let regions = text.regionFrames.map { region in (region.target, region.rects.map { text.convert($0, to: nil) }) }
        let mention = try #require(regions.first { if case .mention(.user(_), _) = $0.0 { true } else { false } }?.1.first)
        let room = try #require(regions.first { if case .mention(.room(_, _), _) = $0.0 { true } else { false } }?.1.first)
        let link = try #require(regions.first { if case .link = $0.0 { true } else { false } }?.1.first)
        let plain = CGPoint(x: mention.maxX + 6, y: mention.midY)
        let pointer = PointerPath(window: scene.window.window)
        let points = [mention, room, link].map { CGPoint(x: $0.midX, y: $0.midY) }

        let declared = points.map(text.cursor(at:))
        let overPlain = text.cursor(at: plain)
        pointer.move(through: [plain, points[0], CGPoint(x: points[0].x + 1, y: points[0].y), points[2], plain])
        let walked = shapes
        let preview = try #require(scene.window.timeline.messagePreview(of: try EventId("$m1")))
        let modal = try #require(DeleteMessageModal.show(preview, in: scene.window.window) { _ in })
        let underScrim = points.map(text.cursor(at:))
        modal.close(confirmed: false)
        await scene.close()

        #expect(declared == [.pointingHand, .pointingHand, .pointingHand], "\(declared)")
        #expect(overPlain == .arrow)
        #expect(walked == [.arrow, .pointingHand, .arrow], "\(walked)")
        #expect(underScrim == [.arrow, .arrow, .arrow], "\(underScrim)")
    }

    /// The bar of the next message may lie over a link of the row above, as Slack's does (one bar for every message, the
    /// owner's report of 2026-11-24): where it lies, the bar has click and cursor priority; beside it the link shows the hand.
    @Test func noHandUnderTheNextMessagesBar() async throws {
        let scene = try await HoverScene.make(direction: .leftToRight, contents: [0: Self.rich])
        let pointer = PointerPath(window: scene.window.window)
        pointer.move(to: scene.inLowerRowAwayFromBar)
        let normalFrame = scene.barFrame()
        let text = try #require(scene.row(scene.upper)).textView
        let linkRects = text.regionFrames.filter { if case .link = $0.target { true } else { false } }.flatMap { $0.rects.map { text.convert($0, to: nil) } }
        let clip = scene.window.timeline.scrollView.contentView
        let shown = clip.convert(clip.bounds, to: nil)
        let samples = linkRects.flatMap { rect in stride(from: rect.minX + 2, to: rect.maxX - 2, by: 4).map { CGPoint(x: $0, y: rect.midY) } }
            .filter { shown.contains($0) }
        let covered = try #require(samples.last)
        let beside = try #require(samples.first)
        let timeline = scene.window.timeline
        let bar = timeline.hoverBar
        let host = timeline.view
        let overlap = CGRect(
            x: covered.x - normalFrame.width / 2, y: covered.y - normalFrame.height / 2,
            width: normalFrame.width, height: normalFrame.height)

        let underNatural = samples.filter { normalFrame.contains($0) }.map { text.cursor(at: $0) }
        let besideNatural = samples.filter { !normalFrame.contains($0) }.map { text.cursor(at: $0) }
        bar.frame = host.convert(overlap, from: nil)
        bar.layoutSubtreeIfNeeded()
        let underBar = text.cursor(at: covered)
        let clear = text.cursor(at: beside)
        await scene.close()

        #expect(underNatural.allSatisfy { $0 == .arrow }, "\(underNatural)")
        #expect(!besideNatural.isEmpty && besideNatural.allSatisfy { $0 == .pointingHand }, "\(besideNatural)")
        #expect(overlap.contains(covered) && !overlap.contains(beside))
        #expect(underBar == .arrow)
        #expect(clear == .pointingHand)
    }

    /// A link preview card declares the hand where a click opens its link, the arrow over Hide Preview, and the arrow
    /// everywhere under the Delete modal's scrim.
    @Test func previewCardShowsTheHandWhereAClickOpensIt() throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 400), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let host = NSView(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
        window.contentView = host
        let card = LinkPreviewCard(try LinkPreviewSupportTests.preview(), image: nil)
        let layout = LinkPreviewCardLayout(card, column: 420)
        let view = LinkPreviewCardView()
        view.show(card, layout: layout)
        view.frame = CGRect(origin: CGPoint(x: 40, y: 40), size: layout.size)
        host.addSubview(view)
        view.layoutSubtreeIfNeeded()
        let frame = view.convert(view.bounds, to: nil)
        let hide = try #require(view.subviews.compactMap { $0 as? NSButton }.first)
        let hideFrame = hide.convert(hide.bounds, to: nil)

        let middle = view.cursor(at: CGPoint(x: frame.midX, y: frame.midY))
        let onHide = view.cursor(at: CGPoint(x: hideFrame.midX, y: hideFrame.midY))
        let preview = MessagePreview(sender: "Noor", senderID: "@noor:example.org", time: "10:00 AM", text: "hello")
        let modal = try #require(DeleteMessageModal.show(preview, in: window) { _ in })
        let underScrim = view.cursor(at: CGPoint(x: frame.midX, y: frame.midY))
        modal.close(confirmed: false)
        window.close()

        #expect(middle == .pointingHand)
        #expect(onHide == .arrow)
        #expect(underScrim == .arrow)
    }
}
