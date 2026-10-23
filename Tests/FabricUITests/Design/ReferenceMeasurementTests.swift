import AppKit
import FabricRichText
import FabricTextLayout
import FabricUI
import Foundation
import Testing

/// The reference measurements of DESIGN.md 2.12 (`Tests/FabricDesignTests/Fixtures/ReferenceMeasurements.json`):
/// every token with an [M] source equals its measured value within the row's tolerance, and, when the owner's captures
/// are on this Mac, each row's pixels and edges are found again in them.
@MainActor
@Suite
struct ReferenceMeasurementTests {
    /// Every check of the 73 rows holds: metrics and sizes within their tolerance in points, text roles at the
    /// measured size and weight, colour roles within their ΔE, the named system roles and materials, symbols, the
    /// values Fabric derives from its tokens (a one-line bubble, the tail's lowest point, the card footer, the photo
    /// width, the text size steps, the glyph lift) and the sent gradient's model at the sampled points.
    @Test func tokensMatchReferenceMeasurements() throws {
        // Arrange
        let table = try ReferenceFixture.load()

        // Act
        let failures = table.rows.flatMap { row in row.checks.compactMap { ReferenceFixture.failure(of: $0, in: row) } }

        // Assert
        #expect(table.rows.map(\.id) == (1...73).map { "M\($0)" })
        #expect(failures.isEmpty, "\(failures)")
    }

    /// Opt-in (the owner's captures live outside the repository): with `FABRIC_OWNER_CAPTURES` naming the folder of
    /// the dark captures, every sample of every row shows its listed colour within the row's ΔE, and every span shows
    /// an edge at both of its listed ends with the listed size in points, so a wrong row cannot hide.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["FABRIC_OWNER_CAPTURES"] != nil))
    func referenceMeasurementsReproduceFromOwnerCaptures() throws {
        // Arrange
        let folder = URL(filePath: ProcessInfo.processInfo.environment["FABRIC_OWNER_CAPTURES"] ?? "", directoryHint: .isDirectory)
        let table = try ReferenceFixture.load()
        var captures = CaptureCache(folder: folder)

        // Act
        var failures: [String] = []
        for row in table.rows {
            for sample in row.samples {
                failures += try captures.failure(of: sample, row: row)
            }
            for span in row.spans {
                failures += try captures.failure(of: span, row: row)
            }
        }

        // Assert
        #expect(table.rows.contains { !$0.samples.isEmpty })
        #expect(failures.isEmpty, "\(failures)")
    }
}

/// The fixture and the checks of its rows.
@MainActor
enum ReferenceFixture {
    /// The fixture's location.
    static let url = SpecTables.repositoryRoot.appending(path: "Tests/FabricDesignTests/Fixtures/ReferenceMeasurements.json")

    /// The decoded table.
    static func load() throws -> ReferenceMeasurements {
        try ReferenceMeasurements.decode(from: Data(contentsOf: url))
    }

    /// Why `check` of `row` fails, or nothing when it holds.
    static func failure(of check: ReferenceCheck, in row: ReferenceRow) -> String? {
        switch check {
        case .metric(let name, let measured, let tolerance):
            guard let token = MetricToken(rawValue: name) else {
                return "\(row.id): no metric \(name)"
            }
            let value = Double(FabricMetric[token])
            return abs(value - measured) <= tolerance ? nil : "\(row.id): \(name) \(value) against \(measured) ± \(tolerance)"
        case .size(let name, let width, let height, let tolerance):
            guard let token = SizeToken(rawValue: name) else {
                return "\(row.id): no size \(name)"
            }
            let size = FabricMetric[token]
            let fits = abs(Double(size.width) - width) <= tolerance && abs(Double(size.height) - height) <= tolerance
            return fits ? nil : "\(row.id): \(name) \(size) against \(width) × \(height) ± \(tolerance)"
        case .font(let name, let points, let weight):
            guard let role = TextRole(rawValue: name) else {
                return "\(row.id): no text role \(name)"
            }
            let style = role.style
            let fits = Double(style.pointSize) == points && style.weight.rawValue == weight
            return fits ? nil : "\(row.id): \(name) \(style.pointSize) \(style.weight) against \(points) \(weight)"
        case .colour(let name, let appearanceName, let over, let hex, let deltaE):
            guard let role = ColourRole(rawValue: name), let appearance = DesignAppearance(rawValue: appearanceName), let target = UInt32(hex, radix: 16)
            else {
                return "\(row.id): unreadable colour check \(name)"
            }
            var value = FabricColor.resolved(role, in: appearance)
            if let over, let background = ColourRole(rawValue: over) {
                value = value.over(FabricColor.resolved(background, in: appearance))
            }
            let difference = value.deltaE(to: SRGBValue(hex: target))
            return difference <= deltaE ? nil : "\(row.id): \(name) \(String(value.hex, radix: 16)) is ΔE \(difference) from \(hex)"
        case .system(let name, let named):
            guard let role = ColourRole(rawValue: name), let system = SystemColour(rawValue: named) else {
                return "\(row.id): unreadable role check \(name)"
            }
            return role.definition.dark == .appKit(system) ? nil : "\(row.id): \(name) is \(role.definition.dark), not \(named)"
        case .material(let name):
            return FabricMaterial.allCases.contains { "\($0)" == name } ? nil : "\(row.id): no material \(name)"
        case .symbol(let name, let symbol):
            return SymbolRole(rawValue: name)?.name == symbol ? nil : "\(row.id): \(name) is not \(symbol)"
        case .derived(let name, let measured, let tolerance):
            guard let value = derived(name) else {
                return "\(row.id): no derived value \(name)"
            }
            return abs(value - measured) <= tolerance ? nil : "\(row.id): \(name) \(value) against \(measured) ± \(tolerance)"
        case .gradient(let y, let height, let hex, let deltaE):
            guard let target = UInt32(hex, radix: 16) else {
                return "\(row.id): unreadable gradient check"
            }
            let model = BubblePalette.fill(at: CGFloat(y), visibleHeight: CGFloat(height), kind: .sent, appearance: .dark)
            let difference = model.deltaE(to: SRGBValue(hex: target))
            return difference <= deltaE ? nil : "\(row.id): model \(String(model.hex, radix: 16)) at y \(y) is ΔE \(difference) from \(hex)"
        }
    }

    /// The values Fabric derives from its tokens, by the fixture's names.
    static func derived(_ name: String) -> Double? {
        switch name {
        case "toolbarCircleCentre": Double(FabricMetric[.toolbarRow] / 2)
        case "oneLineBubbleHeight": Double(BubbleMeasure.oneLineHeight(scale: .standard))
        case "tailLowestDrop": Double(BubbleMeasure.tailLowestPoint(scale: 1).y)
        case "tailLowestInset": Double(-BubbleMeasure.tailLowestPoint(scale: 1).x)
        case "cardFooterOverWhite": FabricColor.cardFooter(edgeMean: SRGBValue(hex: 0xFFFFFF)).usingColorSpace(.sRGB).map { Double($0.redComponent) }
        case "singlePhotoWidth": Double(FabricMetric.mediaBubbleWidth(maxBubbleWidth: 1_000, scale: .standard))
        case "transcriptScaleSteps": Double(TranscriptScale.allCases.count)
        case "transcriptScaleDefaultStep": TranscriptScale.allCases.firstIndex(of: .standard).map { Double($0 + 1) }
        case "tapbackGlyphLift": Double(TapbackGlyphRenderer.glyphLift)
        case "titleChipCompositeLargeMember": Double(FabricMetric[.titleChipComposite] * CompositeAvatarView.largeShare)
        case "monogramShare": Double(FabricFont.monogramShare)
        default: nil
        }
    }
}

/// Bubble values measured from the production layout and shape.
enum BubbleMeasure {
    /// A one-line message's bubble height: the text engine's height of one line of body text plus the vertical insets.
    static func oneLineHeight(scale: TranscriptScale) -> CGFloat {
        let width = (try? LayoutWidth(points: 600)) ?? .narrowest
        let style = StyleSheet(textSize: (try? TextSize(points: Double(scale.bodyPointSize))) ?? .standard, appearance: .dark)
        let request = LayoutRequest(
            document: RichContent.document(plainBody: "See you at the crit."), width: width, style: style, names: NoMentionNames(), details: .allCollapsed)
        let text = TextLayoutEngine.measurement(of: request).height
        return CGFloat(text) + 2 * FabricMetric[.bubbleInsetV, scale: scale]
    }

    /// The tail's lowest point relative to the body's bottom trailing corner (x negative inward, y down), sampled
    /// along the frozen curve.
    static func tailLowestPoint(scale: CGFloat) -> CGPoint {
        let tail = BubbleShape.tail(corner: .zero, scale: scale)
        var start = tail.sideEnd
        var lowest = start
        for segment in tail.segments {
            for step in 0...400 {
                let t = CGFloat(step) / 400, u = 1 - t
                let x = u * u * u * start.x + 3 * u * u * t * segment.control1.x + 3 * u * t * t * segment.control2.x + t * t * t * segment.end.x
                let y = u * u * u * start.y + 3 * u * u * t * segment.control1.y + 3 * u * t * t * segment.control2.y + t * t * t * segment.end.y
                if y > lowest.y {
                    lowest = CGPoint(x: x, y: y)
                }
            }
            start = segment.end
        }
        return lowest
    }
}

/// The owner's captures, decoded to sRGB one at a time.
struct CaptureCache {
    /// The folder of the dark captures.
    let folder: URL
    /// The capture decoded last.
    private var current: DecodedCapture?

    /// A cache over `folder`.
    init(folder: URL) {
        self.folder = folder
    }

    /// Why `sample` fails, or nothing.
    mutating func failure(of sample: CaptureSample, row: ReferenceRow) throws -> [String] {
        let capture = try decoded(sample.file ?? row.file)
        guard let colour = capture.colour(x: sample.x, y: sample.y), let target = UInt32(sample.hex, radix: 16) else {
            return ["\(row.id): sample (\(sample.x), \(sample.y)) outside \(capture.name)"]
        }
        let difference = colour.deltaE(to: SRGBValue(hex: target))
        return difference <= sample.deltaE ? [] : ["\(row.id): \(capture.name) (\(sample.x), \(sample.y)) is \(String(colour.hex, radix: 16)), ΔE \(difference) from \(sample.hex)"]
    }

    /// Why `span` fails, or nothing: each end must show an edge (ΔE above 4 between two pixels inside and two outside),
    /// and the ends must give the listed size.
    mutating func failure(of span: CaptureSpan, row: ReferenceRow) throws -> [String] {
        let capture = try decoded(span.file ?? row.file)
        func point(_ along: Int) -> (Int, Int) {
            span.axis == .x ? (along, span.at) : (span.at, along)
        }
        func colour(_ along: Int) -> SRGBValue? {
            let (x, y) = point(along)
            return capture.colour(x: x, y: y)
        }
        var failures: [String] = []
        for (inside, outside) in [(span.from + 2, span.from - 3), (span.to - 2, span.to + 3)] {
            guard let a = colour(inside), let b = colour(outside) else {
                failures.append("\(row.id): span outside \(capture.name)")
                continue
            }
            if a.deltaE(to: b) <= 4 {
                failures.append("\(row.id): no edge near \(span.axis) \(inside) at \(span.at) in \(capture.name)")
            }
        }
        let points = Double(span.to - span.from) / 2
        if abs(points - span.points) > span.tolerance + 0.5 {
            failures.append("\(row.id): span gives \(points) pt against \(span.points)")
        }
        return failures
    }

    /// The capture numbered `file`, decoded.
    private mutating func decoded(_ file: String) throws -> DecodedCapture {
        if let current, current.number == file {
            return current
        }
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))
        guard let name = names.first(where: { $0.hasPrefix(file + "-") && $0.hasSuffix(".png") }) else {
            throw CaptureError.missing(file)
        }
        let capture = try DecodedCapture(url: folder.appending(path: name), number: file)
        current = capture
        return capture
    }
}

/// A capture converted to an sRGB bitmap.
struct DecodedCapture {
    /// The capture's number.
    let number: String
    /// The file's name.
    let name: String
    /// The bitmap in sRGB.
    let bitmap: NSBitmapImageRep

    /// Decodes `url`, its colour profile converted to sRGB.
    init(url: URL, number: String) throws {
        guard let data = try? Data(contentsOf: url), let rep = NSBitmapImageRep(data: data), let srgb = rep.converting(to: .sRGB, renderingIntent: .default)
        else {
            throw CaptureError.unreadable(url.lastPathComponent)
        }
        bitmap = srgb
        self.number = number
        name = url.lastPathComponent
    }

    /// The colour at a pixel of the capture's grid (row 0 at the top).
    func colour(x: Int, y: Int) -> SRGBValue? {
        guard x >= 0, y >= 0, x < bitmap.pixelsWide, y < bitmap.pixelsHigh, let colour = bitmap.colorAt(x: x, y: y) else {
            return nil
        }
        return SRGBValue(red: colour.redComponent, green: colour.greenComponent, blue: colour.blueComponent)
    }
}

/// Why a capture could not be read.
enum CaptureError: Error {
    /// No capture has the number.
    case missing(String)
    /// The file is not an image.
    case unreadable(String)
}
