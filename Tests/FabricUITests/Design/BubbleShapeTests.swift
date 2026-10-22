import AppKit
import FabricUI
import Foundation
import Testing

/// The bubble of DESIGN.md C5: size, tail, width, mirroring and the frozen tail path.
@MainActor
@Suite
struct BubbleShapeTests {
    /// A one-line message measured by the production text engine at the default scale makes a 32 pt bubble
    /// (16 pt of text plus two 8 pt insets) [M 09, M24], and the bubble's path at that height is a capsule.
    @Test func oneLineBubbleIsThirtyTwoPointsAtDefaultScale() {
        // Arrange
        let scale = TranscriptScale.standard

        // Act
        let height = BubbleMeasure.oneLineHeight(scale: scale)
        let radius = FabricMetric.bubbleRadius(height: height, scale: scale)
        let larger = BubbleMeasure.oneLineHeight(scale: .size26)

        // Assert
        #expect(abs(height - 32) <= 0.5)
        #expect(radius == height / 2)
        #expect(larger > 2 * 28)
    }

    /// Only `single` and `last` carry the tail; a bubble's path gains the tail's region below the body only then, and
    /// the radius and insets do not change with the run position.
    @Test func onlyTheLastBubbleOfARunHasATail() {
        // Arrange
        let body = CGRect(x: 0, y: 0, width: 200, height: 48)

        // Act
        let tails = RunPosition.allCases.map { ($0, $0.tail) }
        let reachesBelow = RunPosition.allCases.map { position in
            BubbleShape.path(body: body, side: .sent, tail: position.tail, scale: .standard).boundingBoxOfPath.maxY > body.maxY + 1
        }

        // Assert
        #expect(tails.filter { $0.1 == .curled }.map(\.0) == [.single, .last])
        #expect(reachesBelow == [true, false, false, true])
    }

    /// The tail curls under the body and never passes the body's side edge, for both sides, both directions and
    /// every scale; it hangs `tailDrop` (5.5 × s) below within 1 pt.
    @Test func tailStaysInsideTheBodyWidth() {
        // Arrange
        let bodies = [CGRect(x: 40, y: 10, width: 32, height: 32), CGRect(x: 40, y: 10, width: 260, height: 84)]

        // Act
        var outside: [String] = []
        var drops: [CGFloat] = []
        for scale in TranscriptScale.allCases {
            for body in bodies {
                let scaled = CGRect(x: body.minX, y: body.minY, width: body.width * scale.factor, height: body.height * scale.factor)
                for side in BubbleSide.allCases {
                    for direction in LayoutDirection.allCases {
                        let box = BubbleShape.path(body: scaled, side: side, tail: .curled, scale: scale, direction: direction).boundingBoxOfPath
                        if box.minX < scaled.minX - 0.01 || box.maxX > scaled.maxX + 0.01 {
                            outside.append("\(scale) \(side) \(direction): \(box)")
                        }
                        drops.append((box.maxY - scaled.maxY) / scale.factor)
                    }
                }
            }
        }

        // Assert
        #expect(outside.isEmpty, "\(outside)")
        #expect(drops.allSatisfy { abs($0 - FabricMetric[.tailDrop]) <= 1 })
    }

    /// No bubble is wider than 0.6 of the transcript, however long its text, and none narrower than tall.
    @Test func bubbleWidthNeverExceedsTheMaximum() {
        // Arrange
        let transcripts: [CGFloat] = [400, 720, 1_100, 1_408]
        let texts: [CGSize] = [CGSize(width: 4, height: 16), CGSize(width: 180, height: 16), CGSize(width: 3_000, height: 160)]

        // Act
        let bodies = transcripts.flatMap { transcript in
            texts.map { (transcript, BubbleGeometry.bodySize(text: $0, transcriptWidth: transcript, scale: .standard)) }
        }

        // Assert
        #expect(bodies.allSatisfy { $0.1.width <= 0.6 * $0.0 + 0.001 })
        #expect(bodies.allSatisfy { $0.1.width >= $0.1.height })
        #expect(BubbleGeometry.textWidthLimit(transcriptWidth: 1_408, scale: .standard) == 0.6 * 1_408 - 24)
        #expect(bodies.contains { $0.1.width == 0.6 * $0.0 })
    }

    /// A received bubble's tail is at the left in left-to-right layouts and at the right in right-to-left ones; a sent
    /// bubble's the other way round; the mirrored path is the reflection of the other.
    @Test func rightToLeftMirrorsSides() {
        // Arrange
        let body = CGRect(x: 0, y: 0, width: 120, height: 40)

        // Act
        let corners = BubbleSide.allCases.flatMap { side in LayoutDirection.allCases.map { BubbleShape.tailCorner(side: side, direction: $0) } }
        let lowestSentLTR = Self.lowestPoint(BubbleShape.outline(body: body, side: .sent, tail: .curled, scale: .standard))
        let lowestReceivedLTR = Self.lowestPoint(BubbleShape.outline(body: body, side: .received, tail: .curled, scale: .standard))
        let lowestSentRTL = Self.lowestPoint(BubbleShape.outline(body: body, side: .sent, tail: .curled, scale: .standard, direction: .rightToLeft))

        // Assert
        #expect(corners == [.right, .left, .left, .right])
        #expect(lowestSentLTR.x > body.midX)
        #expect(lowestReceivedLTR.x < body.midX)
        #expect(abs(lowestSentRTL.x - (body.maxX - lowestSentLTR.x)) < 0.01)
        #expect(abs(lowestSentRTL.x - lowestReceivedLTR.x) < 0.01)
    }

    /// The path of a sent bubble with a tail runs through the frozen points of C5 (P9), times the scale: the side
    /// edge to (X, Y − 13.5), the three cubics with their controls, the bottom edge from (X − 17, Y); its lowest point is
    /// 5.23 pt below the body and 7.39 pt in from the side edge.
    @Test func tailPathMatchesFrozenPoints() {
        // Arrange
        let body = CGRect(x: 10, y: 20, width: 200, height: 64)
        let expected: [[CGFloat]] = [[0, -13.5], [-1, -7.5], [-5.25, -4], [-7.5, -2.25], [-9.5, 1.75], [-6.5, 3.5], [-6.25, 5], [-9.25, 6.25], [-12.5, 2], [-17, 0]]

        // Act
        var results: [TranscriptScale: [CGPoint]] = [:]
        for scale in [TranscriptScale.standard, .size26] {
            results[scale] = Self.tailPoints(of: BubbleShape.outline(body: body, side: .sent, tail: .curled, scale: scale), corner: CGPoint(x: body.maxX, y: body.maxY))
        }
        let lowest = BubbleMeasure.tailLowestPoint(scale: 1)

        // Assert
        for (scale, points) in results {
            let wanted = expected.map { CGPoint(x: $0[0] * scale.factor, y: $0[1] * scale.factor) }
            #expect(points.count == wanted.count, "\(scale)")
            #expect(zip(points, wanted).allSatisfy { abs($0.x - $1.x) < 0.001 && abs($0.y - $1.y) < 0.001 }, "\(scale): \(points)")
        }
        #expect(abs(lowest.y - 5.23) < 0.02)
        #expect(abs(-lowest.x - 7.39) < 0.02)
    }

    /// The lowest of the outline's points.
    static func lowestPoint(_ outline: [PathElement]) -> CGPoint {
        outline.flatMap(\.points).max { $0.y < $1.y } ?? .zero
    }

    /// The tail's points relative to `corner`: the line to the side end, then each curve's controls and end, then the
    /// line along the bottom edge's start.
    static func tailPoints(of outline: [PathElement], corner: CGPoint) -> [CGPoint] {
        guard let start = outline.firstIndex(where: { element in
            if case .line(let point) = element { return abs(point.x - corner.x) < 0.001 && point.y < corner.y }
            return false
        }) else {
            return []
        }
        return outline[start...].prefix(4).flatMap(\.points).map { CGPoint(x: $0.x - corner.x, y: $0.y - corner.y) }
    }
}
