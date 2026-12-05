import AppKit
import FabricCore
import FabricPresentation
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Foundation
import Testing

@testable import FabricUI

/// The replies bar's hover outline (DESIGN.md C53, the owner's change of 2026-11-19): hovered, the bar draws a
/// `cardBackground` fill with a one-pixel `hairline` edge around its content, grown by 3 pt on the leading side, above
/// and below, reaching the text column's end. Read from the drawn pixels (`cacheDisplay`, never the screen): the outline
/// is the content's frame grown by that padding, it is not cut by the row or the table where it reaches past the bar's
/// bounds, nothing of the unhovered bar moves, and the row keeps its height; in both layout directions.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct RepliesBarHoverTests {
    /// The room.
    static let room = try! RoomId("!hover:example.org")
    /// The padding the outline grows the content by on its leading side, above and below.
    static let padding: CGFloat = 3

    /// A drawing of `view`'s whole window content, with its scale.
    struct Picture {
        let bitmap: NSBitmapImageRep
        let root: NSView
        let scale: CGFloat

        /// The colour of the pixel at `point`, a point of the root view; nil outside the drawing.
        func pixel(at point: CGPoint) -> NSColor? {
            let x = Int((point.x * scale).rounded(.down))
            let y = root.isFlipped ? Int((point.y * scale).rounded(.down)) : Int(((root.bounds.height - point.y) * scale).rounded(.down))
            guard x >= 0, y >= 0, x < bitmap.pixelsWide, y < bitmap.pixelsHigh else {
                return nil
            }
            return bitmap.colorAt(x: x, y: y)
        }
    }

    /// Draws `root` as it is now.
    static func picture(of root: NSView) -> Picture {
        root.layoutSubtreeIfNeeded()
        let bitmap = root.bitmapImageRepForCachingDisplay(in: root.bounds) ?? NSBitmapImageRep()
        root.cacheDisplay(in: root.bounds, to: bitmap)
        return Picture(bitmap: bitmap, root: root, scale: CGFloat(bitmap.pixelsWide) / max(root.bounds.width, 1))
    }

    /// The bounding box, in `root`'s points, of the pixels that differ between `before` and `after` inside `area`.
    static func changed(from before: Picture, to after: Picture, in area: CGRect) -> CGRect? {
        let step = 1 / after.scale
        var box: CGRect?
        var y = area.minY + step / 2
        while y < area.maxY {
            var x = area.minX + step / 2
            while x < area.maxX {
                let point = CGPoint(x: x, y: y)
                if before.pixel(at: point) != after.pixel(at: point) {
                    let cell = CGRect(x: x - step / 2, y: y - step / 2, width: step, height: step)
                    box = box.map { $0.union(cell) } ?? cell
                }
                x += step
            }
            y += step
        }
        return box
    }

    /// Whether some pixel inside `band` differs between `before` and `after`.
    static func changes(from before: Picture, to after: Picture, in band: CGRect) -> Bool {
        changed(from: before, to: after, in: band) != nil
    }

    /// The account's thread root with Alice's reply, a message after it: the root's bar, hovered and not. The outline
    /// runs from the padding before the content to the text column's end, 520 pt at most, mirrored in right to left, where
    /// it grows past the bar's right edge.
    @Test(arguments: [NSUserInterfaceLayoutDirection.leftToRight, .rightToLeft])
    func theHoverOutlineGrowsTheContentByItsPaddingUncutAndMovesNothing(_ direction: NSUserInterfaceLayoutDirection) async throws {
        // Arrange
        let store = try await ListsStore.make()
        try await store.join(Self.room, name: "Hover", members: [ListsStore.alice])
        let root = try EventId("$root")
        _ = try await store.sync(
            TimelineWorkTests.messages(6, in: Self.room) + [
                ListsMessage("$root", in: Self.room, from: ListsStore.me, body: "Offsite agenda", at: 1_700_000_200_000),
                Self.threadReply("$reply", from: ListsStore.alice, body: "Count me in", at: 1_700_000_201_000),
                ListsMessage("$after", in: Self.room, from: ListsStore.alice, body: "Lunch at noon", at: 1_700_000_202_000),
            ])
        let window = TimelineWindow(store: store)
        _ = await window.show(Self.room)
        await window.run { RepliesBarNewRepliesTests.bar(of: root, in: window) != nil && window.scheduler.state == .paused }
        let bar = try #require(RepliesBarNewRepliesTests.bar(of: root, in: window))
        let row = try #require(RepliesBarNewRepliesTests.rowView(of: root, in: window))
        let content = try #require(window.window.contentView)
        bar.userInterfaceLayoutDirection = direction
        bar.needsLayout = true
        window.layout()
        let barFrame = bar.frame
        let parts = bar.subviews.map(\.frame)
        let height = row.frame.height
        let unhovered = Self.picture(of: content)
        let barInRoot = bar.convert(bar.bounds, to: content)

        // Act
        bar.setHovered(true)
        window.layout()
        let hovered = Self.picture(of: content)
        let hoveredParts = bar.subviews.map(\.frame)
        let hoveredHeight = row.frame.height
        bar.setHovered(false)
        window.layout()
        let after = Self.picture(of: content)
        await store.release()

        // Assert
        let leading = direction == .rightToLeft
            ? CGRect(x: barInRoot.maxX, y: barInRoot.minY, width: Self.padding, height: barInRoot.height)
            : CGRect(x: barInRoot.minX - Self.padding, y: barInRoot.minY, width: Self.padding, height: barInRoot.height)
        let above = CGRect(x: barInRoot.minX + 8, y: barInRoot.maxY, width: barInRoot.width - 16, height: Self.padding)
        let below = CGRect(x: barInRoot.minX + 8, y: barInRoot.minY - Self.padding, width: barInRoot.width - 16, height: Self.padding)
        let outline = Self.changed(from: unhovered, to: hovered, in: barInRoot.insetBy(dx: -12, dy: -12))
        let width = min(barInRoot.width + Self.padding, RepliesBarView.hoverLimit)
        let expected = CGRect(
            x: direction == .rightToLeft ? barInRoot.maxX + Self.padding - width : barInRoot.minX - Self.padding, y: barInRoot.minY - Self.padding,
            width: width, height: barInRoot.height + 2 * Self.padding)
        let tolerance = 1 / hovered.scale + 0.01
        #expect(Self.changes(from: unhovered, to: hovered, in: leading), "the outline is drawn past the bar's leading edge")
        #expect(Self.changes(from: unhovered, to: hovered, in: above), "the outline is drawn above the bar")
        #expect(Self.changes(from: unhovered, to: hovered, in: below), "the outline is drawn below the bar")
        #expect(
            outline.map { abs($0.minX - expected.minX) <= tolerance && abs($0.maxX - expected.maxX) <= tolerance } == true,
            "the outline spans \(String(describing: outline)), the content grown by its padding is \(expected)")
        #expect(
            outline.map { abs($0.minY - expected.minY) <= tolerance && abs($0.maxY - expected.maxY) <= tolerance } == true,
            "the outline spans \(String(describing: outline)), the content grown by its padding is \(expected)")
        #expect(bar.frame == barFrame, "the bar's frame moved: \(barFrame) to \(bar.frame)")
        #expect(hoveredParts == parts, "the bar's parts moved: \(parts) to \(hoveredParts)")
        #expect(hoveredHeight == height, "the row was \(height) high, hovered \(hoveredHeight)")
        #expect(Self.changed(from: unhovered, to: after, in: barInRoot.insetBy(dx: -12, dy: -12)) == nil, "unhovered, the bar draws as before")
    }

    /// As Slack's bar: at rest the count stands alone, no last reply after it; hovered, the last reply follows the count
    /// and the bar's trailing end holds the › alone, no words before it, with only the hover fill between them.
    @Test func theLastReplyShowsOnlyWhileTheBarIsHovered() throws {
        // Arrange
        let host = NSView(frame: CGRect(x: 0, y: 0, width: 440, height: 40))
        host.appearance = NSAppearance(named: .darkAqua)
        let bar = RepliesBarView()
        bar.frame = CGRect(x: 10, y: 8, width: 400, height: 24)
        host.addSubview(bar)
        bar.show(replies: .exact(1), summary: RepliesSummary(repliers: [], day: "Oct 28", time: "9:46 AM"))
        bar.layoutSubtreeIfNeeded()
        /// The x of every half point column across the bar's middle that differs from the colour at `empty`, in `grid`.
        func inked(_ grid: PixelGrid, empty: CGPoint) -> [CGFloat] {
            let fill = grid.colour(atPoint: empty)
            return stride(from: bar.frame.minX, to: bar.frame.maxX - 1, by: 0.5).filter { x in
                stride(from: bar.frame.minY + 6, to: bar.frame.maxY - 6, by: 0.5).contains { grid.colour(atPoint: CGPoint(x: x, y: $0)) != fill }
            }
        }
        let empty = CGPoint(x: bar.frame.minX + 320, y: bar.frame.midY)

        // Act
        let rest = inked(try PixelGrid(GalleryRenderer.bitmap(of: host)), empty: empty)
        bar.setHovered(true)
        let hovered = inked(try PixelGrid(GalleryRenderer.bitmap(of: host)), empty: empty)

        // Assert
        let countEnd = try #require(rest.last)
        let words = hovered.filter { $0 > countEnd + 4 && $0 < bar.frame.maxX - 30 }
        let arrow = hovered.filter { $0 >= bar.frame.maxX - 30 }
        #expect(countEnd < bar.frame.minX + 60, "at rest the bar draws to \(countEnd), past its count")
        #expect(!words.isEmpty && (words.last ?? 0) < bar.frame.minX + 310, "hovered, the last reply spans \(words.first ?? 0) to \(words.last ?? 0)")
        #expect(!arrow.isEmpty && (arrow.last ?? 0) - (arrow.first ?? 0) <= 8, "hovered, the trailing end draws \(arrow)")
    }

    /// A reply in the thread of `$root` from `sender`.
    static func threadReply(_ id: String, from sender: UserId, body: String, at timestamp: Int64) -> ListsMessage {
        ListsMessage(
            id, in: room, from: sender, type: "m.room.message",
            content: #"{"msgtype":"m.text","body":"\#(body)","m.relates_to":{"rel_type":"m.thread","event_id":"$root","is_falling_back":true,"m.in_reply_to":{"event_id":"$root"}}}"#,
            at: timestamp)
    }
}
