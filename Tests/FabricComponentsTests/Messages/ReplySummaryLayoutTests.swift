import AppKit
import FabricComponents
import Foundation
import Testing

/// The reply summary's faces, count, auxiliary mark and hover cue from one layout.
@MainActor
struct ReplySummaryLayoutTests {
    /// The C53 face widths and gaps at the standard transcript scale.
    static let metrics = ReplySummaryMetrics(faceSide: 24, faceGap: 4, labelGap: 8)

    /// An unread dot moves the count while the faces and outline retain their bounds.
    @Test func anUnreadMarkOnlyMovesTheLabels() {
        // Arrange
        let bounds = CGRect(x: 0, y: 0, width: 480, height: 24)
        let label = CGSize(width: 65, height: 15)
        let left = ReplySummaryLayout(
            bounds: bounds, variant: .bar, faceCount: 2, countSize: label, lastSize: label, unread: false, metrics: Self.metrics)

        // Act
        let unread = ReplySummaryLayout(
            bounds: bounds, variant: .bar, faceCount: 2, countSize: label, lastSize: label, unread: true, metrics: Self.metrics)

        // Assert
        #expect(unread.faces.map(\.minX) == [3, 31])
        #expect(unread.faces == left.faces && unread.hover == left.hover)
        #expect(left.count.minX == 63 && unread.count.minX == 77)
        #expect(unread.dot == CGRect(x: 63, y: 8, width: 8, height: 8))
        #expect(unread.hover == CGRect(x: -3, y: -3, width: 483, height: 30))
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
        #expect(divider.count.maxX == 397)
        #expect(divider.rule == CGRect(x: 0, y: 12, width: 322, height: 1))
    }
}

/// Offscreen cases for the shipped summary face.
@MainActor
struct ReplySummaryGalleryTests {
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
        let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.labelColor]
        let count = NSAttributedString(string: "3 replies", attributes: attributes)
        let last = NSAttributedString(string: "Yesterday", attributes: attributes)
        let cue = NSAttributedString(string: "View thread", attributes: attributes)
        let geometry = ReplySummaryLayout(
            bounds: CGRect(origin: .zero, size: size), variant: self == .divider ? .divider : .bar,
            faceCount: 0, countSize: count.size(), lastSize: last.size(), cueSize: cue.size(),
            unread: self == .unread || self == .mention, metrics: ReplySummaryLayoutTests.metrics)
        let view = ReplySummaryView(ink: { _ in
            ReplySummaryInk(count: count, last: last, cue: cue, chevron: nil, edge: .labelColor,
                            background: .windowBackgroundColor, dot: self == .mention ? .systemRed : .systemBlue)
        }, pixel: { _ in 1 })
        view.hovered = self == .hovered
        view.show(geometry)
        return view
    }
}
