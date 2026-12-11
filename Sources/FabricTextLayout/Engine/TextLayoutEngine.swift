internal import FabricCore
internal import Foundation
internal import Synchronization

/// Core Text work, always off the main actor (ES 1.7.8, BB 6.1, 6.2).
///
/// `measure` and `prepare` are `@concurrent`: they run on the global concurrent executor whatever the caller's
/// isolation, so the main actor can only `await` them and never typesets. `measure` fans a batch out over the
/// processor's cores and returns `Sendable` measurements; `prepare` transfers the shaped text once with
/// `sending`, for the main actor's cache (BB 6.5).
///
/// The synchronous `measurement(of:)` and `preparedText(for:)` run on the caller's executor (under
/// `NonisolatedNonsendingByDefault`) and are for callers already off the main actor that must not suspend: the
/// benchmark harness and the two `@concurrent` entry points themselves.
///
/// Every entry point takes a `LayoutWorkMeter` and binds it for the work it runs (`LayoutMetering`), so a test counts
/// the typesetting, formulas and fonts a call caused; production passes nothing and counts nothing.
///
/// ```swift
/// let measurements = await TextLayoutEngine.measure(requests)      // heights for the visible window
/// let prepared = await TextLayoutEngine.prepare(visibleRequests)   // lines to draw, moved to the main actor
/// ```
package enum TextLayoutEngine {
    /// Measures items in parallel (a task group with one child per chunk of requests); results are in request
    /// order and equal to measuring each request alone. The group is tracked in the caller's activity (backbone 3.7,
    /// CR-W13-41): a tracked caller parks while the chunks typeset, and the chunks count as busy until they return.
    @concurrent package static func measure(_ requests: [LayoutRequest], meter: any LayoutWorkMeter = UnmeteredLayout()) async -> [TextMeasurement] {
        let interval = Signposts.begin(.timelineLayout)
        defer { interval.end() }
        await FontRegistryGate.shared.open()
        let chunks = RequestChunk.split(requests, into: ProcessInfo.processInfo.activeProcessorCount)
        let measured = await LayoutMetering.$meter.withValue(meter) {
            await withTrackedTaskGroup(in: .current, of: MeasuredChunk.self) { group in
                for chunk in chunks {
                    group.addTask("textLayout.measureChunk") {
                        MeasuredChunk(position: chunk.position, measurements: chunk.requests.map { measured($0) })
                    }
                }
                var results: [MeasuredChunk] = []
                while let chunk = await group.next() {
                    results.append(chunk)
                }
                return results
            }
        }
        return measured.sorted { $0.position < $1.position }.flatMap(\.measurements)
    }

    /// Typesets larger batches in parallel and returns lines for the main actor's cache, in request order.
    @concurrent package static func prepare(_ requests: [LayoutRequest], meter: any LayoutWorkMeter = UnmeteredLayout()) async -> sending [PreparedText] {
        let interval = Signposts.begin(.timelineLayout)
        defer { interval.end() }
        await FontRegistryGate.shared.open()
        guard requests.count >= 8 else {
            return LayoutMetering.$meter.withValue(meter) { requests.map { prepared($0) } }
        }
        let chunks = RequestChunk.split(requests, into: min(4, ProcessInfo.processInfo.activeProcessorCount))
        let results = await LayoutMetering.$meter.withValue(meter) {
            await withTrackedTaskGroup(in: .current, of: PreparedChunk.self) { group in
                for chunk in chunks {
                    group.addTask("textLayout.prepareChunk") {
                        PreparedChunk(position: chunk.position, texts: chunk.requests.map { prepared($0) })
                    }
                }
                var results: [PreparedChunk] = []
                while let chunk = await group.next() {
                    results.append(chunk)
                }
                return results
            }
        }
        var prepared: [PreparedText] = []
        prepared.reserveCapacity(requests.count)
        for chunk in results.sorted(by: { $0.position < $1.position }) {
            prepared.append(contentsOf: chunk.take())
        }
        return prepared
    }

    /// Measures one item on the caller's executor, counting its work on `meter`.
    package static func measurement(of request: LayoutRequest, meter: any LayoutWorkMeter = UnmeteredLayout()) -> TextMeasurement {
        LayoutMetering.$meter.withValue(meter) {
            measured(request)
        }
    }

    /// Typesets one item on the caller's executor, decorations included, counting its work on `meter`.
    package static func preparedText(for request: LayoutRequest, meter: any LayoutWorkMeter = UnmeteredLayout()) -> PreparedText {
        LayoutMetering.$meter.withValue(meter) {
            prepared(request)
        }
    }

    /// Reuses the attributed content for the same message, style and disclosure state while resizing.
    package static func preparedText(
        for request: LayoutRequest, reusing source: inout ReflowSource?, meter: any LayoutWorkMeter = UnmeteredLayout()
    ) -> PreparedText {
        LayoutMetering.$meter.withValue(meter) {
            let width = Double(request.width.points)
            if let source, source.supports(width: width) {
                return prepared(LaidOut(source, width: width))
            }
            let newSource = ReflowSource(request, cachingLines: true)
            source = newSource
            return prepared(LaidOut(newSource, width: width))
        }
    }

    package struct ReflowSource {
        fileprivate let metrics: StyleMetrics
        fileprivate let content: BuiltContent
        fileprivate let boundaries: GraphemeBoundaries
        fileprivate let attributed: NSAttributedString
        fileprivate let typesetting: TypesettingSource
        fileprivate let reflowLines: ReflowLines?
        fileprivate let alignmentDirection: TextDirection?
        private let originalWidth: Double
        private let minimumWidth: Double?

        fileprivate init(_ request: LayoutRequest, cachingLines: Bool = false) {
            metrics = StyleMetrics(sheet: request.style)
            originalWidth = Double(request.width.points)
            alignmentDirection = request.alignmentDirection
            let built = AttributedBuilder.content(for: request)
            content = request.excerptStart.map { built.excerpt(from: $0) } ?? built
            let boundaries = GraphemeBoundaries(content.text)
            self.boundaries = boundaries
            let highlights = request.searchHighlights?(content.text).map { boundaries.snap($0).utf16Range } ?? []
            attributed = AttributedAssembly.attributedString(of: content, metrics: metrics, width: originalWidth, searchHighlights: highlights)
            typesetting = TypesettingSource(attributed, spans: content.spans, boundaries: boundaries)
            reflowLines = cachingLines ? ReflowLines() : nil
            minimumWidth = built.hasWidthDependentFormula ? nil : Self.minimumWidth(of: content)
        }

        fileprivate func supports(width: Double) -> Bool {
            if width == originalWidth { return true }
            guard let minimumWidth else { return false }
            return min(originalWidth, width) >= minimumWidth
        }

        // Multi-column tables move their tab stops at every width. A list's tab stop moves only once
        // the column becomes narrow enough to clamp its hanging indent.
        private static func minimumWidth(of content: BuiltContent) -> Double? {
            var minimum = 0.0
            for paragraph in content.paragraphs {
                switch paragraph.format.role {
                case .tableRow(let columns) where columns > 1:
                    return nil
                case .listItem:
                    minimum = max(minimum, 2 * paragraph.format.followingIndent)
                default:
                    break
                }
            }
            return minimum
        }
    }

    /// Measures one item on the caller's executor, on the meter already bound.
    private static func measured(_ request: LayoutRequest) -> TextMeasurement {
        let layout = LaidOut(request)
        let spans = layout.content.spans
        let regions =
            spans.isEmpty
            ? [] : SpanGeometry.regions(of: spans, glyphs: GlyphMap(layout.typeset.lines), boundaries: layout.boundaries)
        return TextMeasurement(height: layout.typeset.height, lineCount: layout.typeset.lines.count, interactiveRegions: regions)
    }

    /// Typesets one item on the caller's executor, decorations included, on the meter already bound.
    private static func prepared(_ request: LayoutRequest) -> PreparedText {
        prepared(LaidOut(request))
    }

    private static func prepared(_ layout: LaidOut) -> PreparedText {
        let lines = layout.typeset.lines
        let spans = layout.content.spans
        let glyphs = GlyphMap(lines)
        let decorations =
            SpanGeometry.blockDecorations(of: layout.typeset.frames, width: layout.width, metrics: layout.metrics)
            + SpanGeometry.inlineDecorations(of: spans, glyphs: glyphs, boundaries: layout.boundaries, metrics: layout.metrics, width: layout.width)
        let objects = spans.compactMap { span -> InlineObjectText? in
            switch span.kind {
            case .inlineImage(let image, _):
                return InlineObjectText(offset: span.range.lowerBound, alt: image.alt)
            case .maths(let maths):
                guard case .typeset = maths.presentation else {
                    return nil
                }
                return InlineObjectText(offset: span.range.lowerBound, alt: maths.source)
            case .listBullet(let shape):
                return InlineObjectText(offset: span.range.lowerBound, alt: UserText(shape.text))
            case .link, .mention, .mentionWords, .spoiler, .disclosure, .inlineCode, .highlight, .strikethrough:
                return nil
            }
        }
        return PreparedText(
            lines: lines, size: LayoutSize(width: layout.width, height: layout.typeset.height),
            interactiveRegions: SpanGeometry.regions(of: spans, glyphs: glyphs, boundaries: layout.boundaries),
            decorations: decorations, attributedString: layout.attributed, boundaries: layout.boundaries, glyphs: glyphs,
            objects: objects,
            maths: SpanGeometry.maths(of: spans, glyphs: glyphs, boundaries: layout.boundaries, metrics: layout.metrics))
    }
}

/// One request taken through the pipeline: built content, grapheme boundaries, attributed string and lines.
private struct LaidOut {
    /// Sizes and colours of the request's sheet.
    let metrics: StyleMetrics
    /// The column width in points.
    let width: Double
    /// The built text.
    let content: BuiltContent
    /// The text's grapheme boundaries.
    let boundaries: GraphemeBoundaries
    /// The attributed string made from `content.text`.
    let attributed: NSAttributedString
    /// The lines.
    let typeset: TypesetText

    /// Lays out `request`.
    init(_ request: LayoutRequest) {
        self.init(TextLayoutEngine.ReflowSource(request), width: Double(request.width.points))
    }

    init(_ source: TextLayoutEngine.ReflowSource, width: Double) {
        self.width = width
        metrics = source.metrics
        content = source.content
        boundaries = source.boundaries
        attributed = source.attributed
        typeset = Typesetter.typeset(source.typesetting, content: content, boundaries: boundaries, width: width,
                                     metrics: metrics, alignmentDirection: source.alignmentDirection, reflowLines: source.reflowLines)
        LayoutMetering.record(.typesetting)
    }
}

/// A contiguous slice of a batch, measured by one child task.
private struct RequestChunk: Sendable {
    /// The slice's position among the chunks, which restores request order.
    let position: Int
    /// The requests.
    let requests: [LayoutRequest]

    /// `requests` split into at most `count` contiguous chunks of nearly equal size, none empty.
    static func split(_ requests: [LayoutRequest], into count: Int) -> [RequestChunk] {
        let parts = max(count, 1)
        let size = max(requests.count / parts + (requests.count % parts == 0 ? 0 : 1), 1)
        return stride(from: 0, to: requests.count, by: size).enumerated().map { position, start in
            RequestChunk(position: position, requests: Array(requests[start..<min(start + size, requests.count)]))
        }
    }
}

/// The measurements of one chunk.
private struct MeasuredChunk: Sendable {
    /// The chunk's position.
    let position: Int
    /// Its measurements in request order.
    let measurements: [TextMeasurement]
}

/// Owns one chunk of non-Sendable text until the preparing task takes it back from its worker.
private final class PreparedChunk: Sendable {
    let position: Int
    private let texts: Mutex<[PreparedText]>

    init(position: Int, texts: sending [PreparedText]) {
        self.position = position
        self.texts = Mutex(texts)
    }

    func take() -> sending [PreparedText] {
        texts.withLock { stored in
            let result = stored
            stored = []
            return result
        }
    }
}
