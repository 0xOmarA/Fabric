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

    /// The body is a rounded rectangle whose straight edges stay on the body's frame: points half a point inside the top
    /// and bottom edges (and, on a bubble tall enough to have straight sides, the leading edge), away from the corners,
    /// are inside the path, and points half a point outside are not, for a one-line capsule and a tall bubble with
    /// continuous corners, with and without the tail.
    @Test func bubbleEdgesRunStraightAlongTheBody() {
        // Arrange
        let bodies = [CGRect(x: 10, y: 10, width: 140, height: 32), CGRect(x: 10, y: 10, width: 260, height: 96)]

        // Act
        var misses: [String] = []
        for body in bodies {
            for tail in BubbleTail.allCases {
                let path = BubbleShape.path(body: body, side: .sent, tail: tail, scale: .standard)
                for fraction in [0.35, 0.5, 0.65] {
                    let x = body.minX + body.width * fraction
                    let y = body.minY + body.height * fraction
                    let sides = body.height > 64
                    let inside = [CGPoint(x: x, y: body.minY + 0.5), CGPoint(x: x, y: body.maxY - 0.5)] + (sides ? [CGPoint(x: body.minX + 0.5, y: y)] : [])
                    let outside = [CGPoint(x: x, y: body.minY - 0.5), CGPoint(x: body.minX - 0.5, y: y), CGPoint(x: body.maxX + 0.5, y: y)]
                    misses += inside.filter { !path.contains($0) }.map { "\(body.size) \(tail): \($0) outside" }
                    misses += outside.filter { path.contains($0) }.map { "\(body.size) \(tail): \($0) inside" }
                }
            }
        }

        // Assert
        #expect(misses.isEmpty, "\(misses)")
    }

    /// A bubble layer drawn offscreen fills its tail below the body (the fill reaches past the layer's bounds) in the
    /// body's colour, and a bubble without a tail leaves the same spot to the background.
    @Test func bubbleLayerFillsTheTailBelowTheBody() throws {
        // Arrange
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 200, height: 100), styleMask: [.borderless], backing: .buffered, defer: true)
        window.appearance = NSAppearance(named: .darkAqua)
        let host = FlippedHost(frame: CGRect(x: 0, y: 0, width: 200, height: 100))
        host.wantsLayer = true
        window.contentView = host
        let tailed = BubbleLayer(), plain = BubbleLayer()
        tailed.frame = CGRect(x: 20, y: 10, width: 120, height: 32)
        plain.frame = CGRect(x: 20, y: 50, width: 120, height: 32)
        host.layer?.addSublayer(tailed)
        host.layer?.addSublayer(plain)
        let stops = BubbleStops(top: SRGBValue(hex: 0x0091FF), bottom: SRGBValue(hex: 0x0091FF))

        // Act
        tailed.apply(BubbleStyle(side: .sent, tail: .curled, variant: .own(.sent, stops)), appearance: .dark, options: .standard)
        plain.apply(BubbleStyle(side: .sent, tail: .none, variant: .own(.sent, stops)), appearance: .dark, options: .standard)
        let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        let scale = CGFloat(rep.pixelsWide) / host.bounds.width
        let tailPixel = try #require(rep.colorAt(x: Int((140 - 10) * scale), y: Int((42 + 2.5) * scale))?.usingColorSpace(.sRGB))
        let plainPixel = try #require(rep.colorAt(x: Int((140 - 10) * scale), y: Int((82 + 2.5) * scale))?.usingColorSpace(.sRGB))
        let bodyPixel = try #require(rep.colorAt(x: Int(80 * scale), y: Int(26 * scale))?.usingColorSpace(.sRGB))

        // Assert
        let tailColour = SRGBValue(red: tailPixel.redComponent, green: tailPixel.greenComponent, blue: tailPixel.blueComponent)
        let plainColour = SRGBValue(red: plainPixel.redComponent, green: plainPixel.greenComponent, blue: plainPixel.blueComponent)
        let bodyColour = SRGBValue(red: bodyPixel.redComponent, green: bodyPixel.greenComponent, blue: bodyPixel.blueComponent)
        #expect(tailColour.deltaE(to: bodyColour) < 5)
        #expect(plainColour.deltaE(to: bodyColour) > 30)
        #expect(!window.isVisible)
    }

    /// The fill's and the image's masks live in frames that reach past the body by the tail's room; carried into the
    /// layer's coordinates they cover what the edge and the selection draw (the same bounding box, and the same answer
    /// for every point of a grid around it), and that path's body sits on the layer's frame: the side away from the
    /// tail on the frame's edge, the tail's side on the frame's other edge or the tail's lowest point beyond it. Both
    /// sides, both tails, two scales and two sizes, under a flipped and an unflipped parent, so a mask left in the
    /// layer's coordinates (riding the room above the frame) fails.
    @Test func bubbleMasksCoverTheEdgesPathOnTheLayerFrame() throws {
        // Arrange
        let parents = [true, false].map { flipped in
            let parent = CALayer()
            parent.isGeometryFlipped = flipped
            return parent
        }
        let sizes = [CGSize(width: 120, height: 32), CGSize(width: 240, height: 90)]

        // Act
        var misses: [String] = []
        var flips: Set<Bool> = []
        for parent in parents {
            for scale in [TranscriptScale.standard, .size26] {
                for side in BubbleSide.allCases {
                    for tail in BubbleTail.allCases {
                        for size in sizes {
                            let bubble = BubbleLayer()
                            parent.addSublayer(bubble)
                            bubble.frame = CGRect(origin: CGPoint(x: 20, y: 30), size: size)
                            bubble.apply(BubbleStyle(side: side, tail: tail, variant: .media, selection: .selected, scale: scale), appearance: .dark, options: .standard)
                            let flipped = bubble.contentsAreFlipped()
                            flips.insert(flipped)
                            let label = "flipped \(flipped) \(scale) \(side) \(tail) \(size)"
                            let edge = try #require(bubble.edge.path, "\(label)")
                            let box = edge.boundingBoxOfPath
                            let samples = Self.samples(around: box)
                            let inside = samples.map { edge.contains($0) }
                            for (name, path) in [
                                ("selection", bubble.selectionOverlay.path), ("fill mask", Self.maskPath(of: bubble.fill)),
                                ("media mask", Self.maskPath(of: bubble.media)),
                            ] {
                                let other = try #require(path, "\(label) \(name)")
                                let otherBox = other.boundingBoxOfPath
                                let corners = [abs(otherBox.minX - box.minX), abs(otherBox.maxX - box.maxX), abs(otherBox.minY - box.minY), abs(otherBox.maxY - box.maxY)]
                                let disagreeing = zip(samples, inside).filter { other.contains($0.0) != $0.1 }.count
                                if corners.contains(where: { $0 > 0.001 }) || disagreeing > 0 {
                                    misses.append("\(label): the \(name) covers \(otherBox), the edge \(box), \(disagreeing) points differ")
                                }
                            }
                            let away = flipped ? box.minY : size.height - box.maxY
                            let beyond = flipped ? box.maxY - size.height : -box.minY
                            let drop = tail == .curled ? BubbleMeasure.tailLowestPoint(scale: scale.factor).y : 0
                            if abs(box.minX) > 0.01 || abs(box.maxX - size.width) > 0.01 || abs(away) > 0.01 || abs(beyond - drop) > 0.05 {
                                misses.append("\(label): the body is off the frame: \(box)")
                            }
                        }
                    }
                }
            }
        }

        // Assert
        #expect(flips == [true, false])
        #expect(misses.isEmpty, "\(misses)")
    }

    /// Drawn offscreen in a flipped host (as the transcript is) and an unflipped one, a bubble's colour runs down its
    /// middle column from exactly the layer frame's top row to its bottom row (scanning 12 pt beyond each, more than
    /// the tail's room), for a plain bubble with the tail and a selected one without: a fill or selection overlay that
    /// rides above or below the frame moves the first or last row of the body's colour.
    @Test func bubbleFillMeetsTheLayerFrameTopAndBottom() throws {
        // Arrange
        let frames = [CGRect(x: 20, y: 20, width: 120, height: 32), CGRect(x: 20, y: 80, width: 160, height: 64)]
        let styles: [BubbleStyle] = [
            BubbleStyle(side: .received, tail: .curled, variant: .received), BubbleStyle(side: .sent, tail: .none, variant: .received, selection: .selected),
        ]
        let hosts: [NSView] = [FlippedHost(frame: CGRect(x: 0, y: 0, width: 200, height: 180)), NSView(frame: CGRect(x: 0, y: 0, width: 200, height: 180))]
        var windows: [NSWindow] = []
        for host in hosts {
            let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: true)
            window.appearance = NSAppearance(named: .darkAqua)
            host.wantsLayer = true
            window.contentView = host
            windows.append(window)
        }

        // Act
        var rows: [String: [Int]] = [:]
        var expected: [String: [Int]] = [:]
        for host in hosts {
            for (frame, style) in zip(frames, styles) {
                let bubble = BubbleLayer()
                bubble.frame = frame
                host.layer?.addSublayer(bubble)
                bubble.apply(style, appearance: .dark, options: .standard)
            }
            let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: rep)
            let scale = CGFloat(rep.pixelsWide) / host.bounds.width
            for (frame, style) in zip(frames, styles) {
                let label = "flipped \(host.isFlipped) \(style.selection)"
                let top = host.isFlipped ? frame.minY : host.bounds.height - frame.maxY
                let column = Int(frame.midX * scale)
                let centre = try #require(Self.colour(in: rep, x: column, y: Int((top + frame.height / 2) * scale)))
                let near = Int(max(0, (top - 12) * scale))..<Int(min(CGFloat(rep.pixelsHigh), (top + frame.height + 12) * scale))
                let filled = near.filter { row in
                    Self.colour(in: rep, x: column, y: row).map { $0.deltaE(to: centre) < 5 } ?? false
                }
                rows[label] = [filled.first ?? -1, filled.last ?? -1]
                expected[label] = [Int((top * scale).rounded()), Int(((top + frame.height) * scale).rounded()) - 1]
            }
        }

        // Assert
        #expect(rows.count == 4)
        for (label, wanted) in expected {
            let got = rows[label] ?? []
            #expect(got.count == 2 && zip(got, wanted).allSatisfy { abs($0 - $1) <= 1 }, "\(label): rows \(got), frame rows \(wanted)")
        }
        #expect(windows.allSatisfy { !$0.isVisible })
    }

    /// The path of `layer`'s shape mask carried into `layer`'s superlayer's coordinates (the mask's frame lies in the
    /// layer's, which lies in its superlayer's), so it compares with paths drawn by the bubble layer itself.
    static func maskPath(of layer: CALayer) -> CGPath? {
        guard let mask = layer.mask as? CAShapeLayer, let path = mask.path else {
            return nil
        }
        let moved = CGMutablePath()
        moved.addPath(path, transform: CGAffineTransform(translationX: layer.frame.minX + mask.frame.minX, y: layer.frame.minY + mask.frame.minY))
        return moved
    }

    /// Points a quarter point off a 1 pt grid over `box` and 2 pt around it, so none lies on a straight edge of a
    /// body whose frame is in whole points, and a path shifted by a point or more contains a different set of them.
    static func samples(around box: CGRect) -> [CGPoint] {
        let columns = Int((box.width + 4).rounded(.up)), rows = Int((box.height + 4).rounded(.up))
        return (0..<rows).flatMap { row in
            (0..<columns).map { column in CGPoint(x: box.minX - 2 + CGFloat(column) + 0.25, y: box.minY - 2 + CGFloat(row) + 0.25) }
        }
    }

    /// The sRGB colour of the pixel at (`x`, `y`) from the top of `rep`, when it is opaque enough to be drawn.
    static func colour(in rep: NSBitmapImageRep, x: Int, y: Int) -> SRGBValue? {
        guard let pixel = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB), pixel.alphaComponent > 0.5 else {
            return nil
        }
        return SRGBValue(red: pixel.redComponent, green: pixel.greenComponent, blue: pixel.blueComponent)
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

/// A flipped, layer-backed host, as the transcript's views are.
final class FlippedHost: NSView {
    /// The transcript lays out top to bottom.
    override var isFlipped: Bool {
        true
    }
}
