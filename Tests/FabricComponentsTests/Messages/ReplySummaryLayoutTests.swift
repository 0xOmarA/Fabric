import AppKit
import FabricComponents
import Foundation
import Testing

/// The reply summary's faces, count, auxiliary mark and hover cue from one layout.
@MainActor
struct ReplySummaryLayoutTests {
    /// The C53 face widths and gaps at the standard transcript scale.
    static let metrics = ReplySummaryMetrics(faceSide: 24, faceGap: 4, labelGap: 8, countGap: 7)

    /// An unread dot moves the count while the faces and the outline keep their places: the faces 5 pt inside Slack's
    /// 34 pt box, the count 7 pt after them, and the outline the box itself.
    @Test func anUnreadMarkOnlyMovesTheLabels() {
        // Arrange
        let bounds = CGRect(x: 0, y: 0, width: 480, height: 34)
        let label = CGSize(width: 65, height: 15)
        let left = ReplySummaryLayout(
            bounds: bounds, variant: .bar, faceCount: 2, countSize: label, lastSize: label, unread: false, metrics: Self.metrics)

        // Act
        let unread = ReplySummaryLayout(
            bounds: bounds, variant: .bar, faceCount: 2, countSize: label, lastSize: label, unread: true, metrics: Self.metrics)

        // Assert
        #expect(unread.faces.map(\.minX) == [5, 33] && unread.faces.allSatisfy { $0.minY == 5 })
        #expect(unread.faces == left.faces && unread.hover == left.hover)
        #expect(left.count.minX == 64 && unread.count.minX == 78)
        #expect(unread.dot == CGRect(x: 64, y: 13, width: 8, height: 8))
        #expect(unread.hover == bounds)
    }

    /// The divider mirrors its count and line, with no avatar stack or action cue.
    @Test func theDividerMirrorsWithoutTakingTheBarsControls() {
        // Arrange
        let bounds = CGRect(x: 0, y: 0, width: 400, height: 24)
        let label = CGSize(width: 65, height: 15)

        // Act
        let divider = ReplySummaryLayout(
            bounds: bounds, variant: .divider, faceCount: 2, countSize: label, lastSize: label, unread: true, rightToLeft: true, metrics: Self.metrics)

        // Assert
        #expect(divider.faces.isEmpty)
        #expect(divider.dot == nil && divider.hover == nil && divider.cue == nil)
        #expect(divider.count.maxX == 395)
        #expect(divider.rule == CGRect(x: 0, y: 12, width: 318, height: 1))
    }
}

/// Offscreen cases for the shipped summary face.
@MainActor
struct ReplySummaryGalleryTests {
    /// The narrow bar elides the time on hover and holds an eight-point gap before the cue in either direction.
    @Test(arguments: [ComponentGalleryAppearance.light, .dark], [false, true])
    func theTimeKeepsItsLaneWhenViewThreadAppears(appearance: ComponentGalleryAppearance, rightToLeft: Bool) throws {
        // Arrange
        let canvas = CGSize(width: 320, height: 64)
        let bounds = CGRect(x: 0, y: 0, width: 300, height: 28)
        let type = NSFont.systemFont(ofSize: 13)
        let picture = NSImage(systemSymbolName: rightToLeft ? "chevron.left" : "chevron.right", accessibilityDescription: nil)
        let icon = picture?.withSymbolConfiguration(.init(paletteColors: [appearance == .dark ? .white : .black]))
        let ink = ReplySummaryInk(
            labels: ("3 replies", "Last reply Wednesday at 12:48 PM", "View thread"), type: (type, type, type),
            countColour: .linkColor, secondary: .labelColor, chevron: icon, edge: .separatorColor,
            background: .controlBackgroundColor, dot: .systemBlue, rightToLeft: rightToLeft)
        let geometry = ReplySummaryLayout(
            bounds: bounds, variant: .bar, faceCount: 0, countSize: ink.count.size(), lastSize: ink.last.size(),
            cueSize: ink.cue.size(), chevronSize: CGSize(width: 10, height: 10),
            rightToLeft: rightToLeft, metrics: ReplySummaryLayoutTests.metrics)

        // Act
        let rest = try #require(geometry.lastReply)
        let time = try #require(geometry.lastReplyOnHover)
        let cue = try #require(geometry.cue)
        let stem = "reply-lanes-\(appearance)-\(rightToLeft)"
        for hovered in [false, true] {
            let rendered = try #require(ComponentGallery.bitmap(size: canvas, appearance: appearance) { _ in
                let frame = CGRect(origin: .zero, size: canvas)
                let host = NSView(frame: frame)
                host.addSubview(MessageGalleryPictures.panel(frame))
                let view = ReplySummaryView(ink: { _ in ink }, pixel: { _ in 0.5 })
                view.frame = bounds.offsetBy(dx: 10, dy: 18)
                view.show(geometry)
                view.hovered = hovered
                host.addSubview(view)
                return host
            })
            try MessageGalleryPictures.save(rendered, as: stem + (hovered ? "-hover" : "-rest"))
        }

        // Assert
        #expect(time.width < rest.width)
        #expect(!time.intersects(geometry.count) && !time.intersects(cue))
        #expect(abs((rightToLeft ? time.minX - cue.maxX : cue.minX - time.maxX) - 8) < 0.01)
        #expect(geometry.chevron != nil && geometry.hover != nil)
    }

    /// All applicable variants of reply summary ink.
    @Test(arguments: ComponentGalleryAppearance.allCases, ReplySummarySample.allCases)
    func theSelectedVariantUsesItsMeasuredInk(appearance: ComponentGalleryAppearance, state: ReplySummarySample) throws {
        // Arrange
        let size = CGSize(width: 260, height: 24)
        let sample = state.view(size: size)

        // Act
        let bitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in sample })
        let ink = try DatePillTests.pixel(in: bitmap, x: 508, y: 24)
        let background = try DatePillTests.pixel(in: bitmap, x: 12, y: 4)
        let dot = try DatePillTests.pixel(in: bitmap, x: 14, y: 24)
        let red = try #require(dot.first)
        let blue = try #require(dot.dropFirst(2).first)
        let clear = Data([0, 0, 0, 0])

        // Assert
        switch state {
        case .divider:
            #expect(ink != clear && background == clear)
        case .hovered:
            #expect(ink != clear && background != clear)
        case .bar:
            #expect(ink == clear && background == clear)
        case .unread:
            #expect(ink == clear && background == clear && blue > red)
        case .mention:
            #expect(ink == clear && background == clear && red > blue)
        }
    }
}

/// Reachable ink states of the production summary face.
enum ReplySummarySample: CaseIterable, Sendable {
    /// The bar at rest.
    case bar
    /// The bar's hover cue.
    case hovered
    /// A new reply.
    case unread
    /// An unread mention.
    case mention
    /// The divider in its own thread.
    case divider

    /// Creates the production view with a measured fixture in the current appearance.
    @MainActor
    func view(size: CGSize) -> ReplySummaryView {
        let type = NSFont.systemFont(ofSize: 13)
        let ink = ReplySummaryInk(
            labels: ("3 replies", "Yesterday", "View thread"), type: (type, type, type), countColour: .labelColor,
            secondary: .labelColor, chevron: nil, edge: .labelColor, background: .windowBackgroundColor,
            dot: self == .mention ? .systemRed : .systemBlue)
        let geometry = ReplySummaryLayout(
            bounds: CGRect(origin: .zero, size: size), variant: self == .divider ? .divider : .bar,
            faceCount: 0, countSize: ink.count.size(), lastSize: ink.last.size(), cueSize: ink.cue.size(),
            unread: self == .unread || self == .mention, metrics: ReplySummaryLayoutTests.metrics)
        let view = ReplySummaryView(ink: { _ in ink }, pixel: { _ in 1 })
        view.hovered = self == .hovered
        view.show(geometry)
        return view
    }
}
