import AppKit
import FabricPresentation
@testable import FabricUI

/// What a person sees of a list's rows across its frames: after every frame the probe records which row view shows
/// each row and how many times it was configured, and renders the window's content into a bitmap with the views' own
/// drawing (`cacheDisplay`, never a picture of the screen). Between two frames a row other than the ones an update is
/// about may move, and nothing else: a row that got another view, was configured again, changed height or whose
/// pixels differ (blank, a placeholder, another look) is a row the person saw drawn again, which is the flicker the
/// owner reported on every send (2026-11-17).
///
/// It watches any table: the timeline (`init(timeline:root:)`), the conversation list, a tab's list. A test takes a
/// `shot()` after each frame and asks `changes(from:to:exempt:)` what happened to the other rows; an update path that
/// reloads everything, or remakes a row whose content did not change, fails there.
@MainActor
final class RowRedrawProbe {
    /// One frame as the probe saw it.
    struct Shot {
        /// The view object showing each row the table has a view for.
        let views: [AnyHashable: ObjectIdentifier]
        /// How many times each of those views was configured.
        let configured: [AnyHashable: Int]
        /// The rows fully inside the viewport, with their rectangles in the root view's coordinates.
        let shown: [AnyHashable: NSRect]
        /// The rows the list showed, in order.
        let order: [AnyHashable]
        /// The root view's drawing.
        let pixels: ProbePixels
        /// Pixels per point of the drawing.
        let scale: CGFloat
        /// The root view's height in points.
        let height: CGFloat
        /// The drawing.
        let bitmap: NSBitmapImageRep
        /// The controls floating over the rows (the transcript's unread bar), in the root view's coordinates.
        var floating: [NSRect] = []

        /// The drawing as PNG data, to look at.
        var png: Data? {
            bitmap.representation(using: .png, properties: [:])
        }
    }

    /// The table watched.
    let table: NSTableView
    /// The view whose drawing is compared: the window's content.
    let root: NSView
    /// The rows the table shows, in order, by identity.
    private let rows: () -> [AnyHashable]
    /// A row view's row and how many times it was configured; nil for a view the probe does not count.
    private let identify: (NSTableRowView) -> (row: AnyHashable, configurations: Int)?
    /// Rows that draw across the edges of their neighbours (the timeline's New line).
    private let overlays: Set<AnyHashable>
    /// The frames of the controls floating over the rows, in the root view's coordinates: the transcript's unread bar,
    /// which comes and goes over whatever row lies under it.
    private let floats: () -> [NSRect]

    /// A probe of `table`, whose rows are `rows`, telling its views apart with `identify`, drawing `root`.
    init(
        table: NSTableView, root: NSView, overlays: Set<AnyHashable> = [], rows: @escaping () -> [AnyHashable],
        identify: @escaping (NSTableRowView) -> (row: AnyHashable, configurations: Int)?, floats: @escaping () -> [NSRect] = { [] }
    ) {
        self.table = table
        self.root = root
        self.rows = rows
        self.identify = identify
        self.overlays = overlays
        self.floats = floats
    }

    /// A probe of a timeline's rows.
    convenience init(timeline: TimelineViewController, root: NSView) {
        self.init(
            table: timeline.table, root: root, overlays: [AnyHashable(TimelineRowID.readMarker)], rows: { timeline.displayed.map { AnyHashable($0.id) } },
            identify: { view in
                guard let row = view as? TimelineRowView, let id = row.item?.id else {
                    return nil
                }
                return (AnyHashable(id), row.configurationCount)
            },
            floats: {
                let bar = timeline.unreadBar
                guard !bar.isHidden, bar.isDescendant(of: root) else {
                    return []
                }
                // The glass draws a soft edge past its bounds, which samples what lies beside it.
                return [bar.convert(bar.bounds, to: root).insetBy(dx: -RowRedrawProbe.glassEdge, dy: -RowRedrawProbe.glassEdge)]
            })
    }

    /// The frame as it stands now.
    func shot() -> Shot {
        var views: [AnyHashable: ObjectIdentifier] = [:]
        var configured: [AnyHashable: Int] = [:]
        table.enumerateAvailableRowViews { view, _ in
            guard let (row, configurations) = identify(view) else {
                return
            }
            views[row] = ObjectIdentifier(view)
            configured[row] = configurations
        }
        let order = rows()
        let viewport = table.enclosingScrollView.map { $0.contentView.convert($0.contentView.documentVisibleRect, to: root) } ?? root.bounds
        var shown: [AnyHashable: NSRect] = [:]
        for index in 0..<min(table.numberOfRows, order.count) {
            let rect = table.convert(table.rect(ofRow: index), to: root)
            if viewport.contains(rect.insetBy(dx: 0.5, dy: 0.5)), rect.height >= 1 {
                shown[order[index]] = rect
            }
        }
        let bitmap = root.bitmapImageRepForCachingDisplay(in: root.bounds) ?? NSBitmapImageRep()
        root.cacheDisplay(in: root.bounds, to: bitmap)
        let scale = root.bounds.height > 0 ? CGFloat(bitmap.pixelsHigh) / root.bounds.height : 1
        var shot = Shot(views: views, configured: configured, shown: shown, order: order, pixels: ProbePixels(bitmap), scale: scale, height: root.bounds.height, bitmap: bitmap)
        shot.floating = floats()
        return shot
    }

    /// `changes(from:to:exempt:)` for a timeline's rows.
    func changes(from before: Shot, to after: Shot, exempt: Set<TimelineRowID>) -> [String] {
        changes(from: before, to: after, exempt: Set(exempt.map(AnyHashable.init)))
    }

    /// What happened between `before` and `after` to the rows other than `exempt`, one sentence each: a row that got
    /// another view, a row view configured again, a row on screen in both whose height or pixels differ. Empty when the
    /// other rows only moved.
    ///
    /// A row that draws across its neighbours' edges (`overlays`: the New line) changes their pixels in a frame where
    /// it comes or goes while they keep their views: their pixels are not compared then. Nor are those of a row under
    /// a floating control (the unread bar) in either frame: the glass draws what lies under it and around it, so the
    /// row's pixels there change with its neighbours' and with the control coming or going.
    func changes(from before: Shot, to after: Shot, exempt: Set<AnyHashable>) -> [String] {
        let beside = (before: besideOverlays(before), after: besideOverlays(after))
        let overlaysMoved = beside.before != beside.after
        let floating = before.floating + after.floating
        var found: [String] = []
        for (row, view) in before.views where !exempt.contains(row) {
            guard let now = after.views[row] else {
                continue
            }
            if now != view {
                found.append("\(row) got another row view")
            } else if after.configured[row] != before.configured[row] {
                found.append("\(row) was configured again")
            }
        }
        for (row, rect) in before.shown where !exempt.contains(row) {
            guard let moved = after.shown[row] else {
                continue
            }
            guard abs(moved.height - rect.height) < 0.5 else {
                found.append("\(row) changed height from \(rect.height) to \(moved.height)")
                continue
            }
            if overlaysMoved, beside.before.union(beside.after).contains(row) {
                continue
            }
            if floating.contains(where: { $0.intersects(rect) || $0.intersects(moved) }) {
                continue
            }
            if let difference = Self.difference(of: rect, in: before, and: moved, in: after) {
                found.append("\(row) drew differently: \(difference)")
            }
        }
        return found.sorted()
    }

    /// The rows directly above and below an overlay row in `shot`.
    private func besideOverlays(_ shot: Shot) -> Set<AnyHashable> {
        var rows: Set<AnyHashable> = []
        for (index, row) in shot.order.enumerated() where overlays.contains(row) {
            rows.formUnion([index - 1, index + 1].filter(shot.order.indices.contains).map { shot.order[$0] })
        }
        return rows
    }

    /// How far past a glass control's bounds its soft edge draws, in points.
    static let glassEdge: CGFloat = 16

    /// The pixels a row may differ by and still be the same drawing: a row moved by a fraction of a point lands its
    /// antialiased edge on another pixel (one pixel of 93,440 in the conversation list's move, 2026-11-17). A row drawn
    /// blank, as a placeholder or with other words differs by hundreds of pixels or more.
    static let edgePixels = 16

    /// How many pixels of `rect` in `before` differ from `moved` in `after`, said in words; nil when none does.
    private static func difference(of rect: NSRect, in before: Shot, and moved: NSRect, in after: Shot) -> String? {
        guard before.pixels.bytesPerPixel == after.pixels.bytesPerPixel, before.scale == after.scale else {
            return "the drawings cannot be compared"
        }
        let scale = before.scale
        let width = Int((rect.width * scale).rounded(.down))
        let rows = Int((rect.height * scale).rounded(.down))
        let x0 = Int((rect.minX * scale).rounded())
        let top0 = Int(((before.height - rect.maxY) * scale).rounded())
        let x1 = Int((moved.minX * scale).rounded())
        let top1 = Int(((after.height - moved.maxY) * scale).rounded())
        var differing = 0
        for line in 0..<rows where before.pixels.line(x: x0, y: top0 + line, count: width) != after.pixels.line(x: x1, y: top1 + line, count: width) {
            for column in 0..<width where before.pixels.pixel(x: x0 + column, y: top0 + line) != after.pixels.pixel(x: x1 + column, y: top1 + line) {
                differing += 1
            }
        }
        return differing <= Self.edgePixels ? nil : "\(differing) of \(width * rows) pixels"
    }

    /// Whether the row's rectangle in `shot` holds more than one colour: a row that draws something, which a probe that
    /// compares drawings needs to be true of the rows it compares.
    static func draws(_ row: AnyHashable, in shot: Shot) -> Bool {
        guard let rect = shot.shown[row] else {
            return false
        }
        let x0 = Int(rect.minX * shot.scale)
        let top = Int((shot.height - rect.maxY) * shot.scale)
        let first = shot.pixels.pixel(x: x0, y: top)
        for line in 0..<Int(rect.height * shot.scale) {
            for column in 0..<Int(rect.width * shot.scale) where shot.pixels.pixel(x: x0 + column, y: top + line) != first {
                return true
            }
        }
        return false
    }
}

/// A drawing's pixels, copied out of its bitmap.
struct ProbePixels {
    /// The bytes, row after row from the top.
    let bytes: Data
    /// Bytes per row.
    let bytesPerRow: Int
    /// Bytes per pixel.
    let bytesPerPixel: Int
    /// Width in pixels.
    let width: Int
    /// Height in pixels.
    let height: Int

    /// The pixels of `bitmap`; none when it has no image.
    init(_ bitmap: NSBitmapImageRep) {
        guard let image = bitmap.cgImage, let data = image.dataProvider?.data else {
            self.bytes = Data()
            bytesPerRow = 0
            bytesPerPixel = 4
            width = 0
            height = 0
            return
        }
        bytes = data as Data
        bytesPerRow = image.bytesPerRow
        bytesPerPixel = max(image.bitsPerPixel / 8, 1)
        width = image.width
        height = image.height
    }

    /// `count` pixels from `x`, `y` (from the top) as their bytes, cut at the drawing's edges.
    func line(x: Int, y: Int, count: Int) -> Data {
        guard y >= 0, y < height else {
            return Data()
        }
        let first = max(x, 0)
        let last = min(x + count, width)
        guard first < last else {
            return Data()
        }
        return bytes.subdata(in: (y * bytesPerRow + first * bytesPerPixel)..<(y * bytesPerRow + last * bytesPerPixel))
    }

    /// The pixel at `x`, `y` (from the top) as its bytes; empty outside the drawing.
    func pixel(x: Int, y: Int) -> Data {
        guard x >= 0, y >= 0, x < width, y < height else {
            return Data()
        }
        let start = y * bytesPerRow + x * bytesPerPixel
        return bytes.subdata(in: start..<(start + bytesPerPixel))
    }
}
