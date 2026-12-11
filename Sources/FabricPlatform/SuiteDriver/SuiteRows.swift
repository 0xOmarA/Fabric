package import AppKit
internal import FabricCore
internal import Foundation

/// A view that stands for one row of a list, which the in-app driver reads as it is drawn (`rows`, `rows-record`):
/// the timeline's message element, which answers for its row view.
@MainActor
package protocol SuiteDrawnRow: NSView {
    /// What the row draws now; nil when the view stands for no row (a reused view not placed yet).
    var suiteRowState: SuiteRowState? { get }
    /// The drawn message body, for a render of the view alone.
    var suiteBodyView: NSView? { get }
}

/// One text or mark a row draws, with its frame in the window.
package struct SuiteDrawnPart: Sendable, Equatable {
    /// The text drawn, or the mark's shape (its kind and parameters, as Swift describes them: "rounded(…)", "symbol(…)").
    package let name: String
    /// Where it is drawn, in the window's coordinates.
    package let frame: NSRect

    /// A part from its name and frame.
    package init(name: String, frame: NSRect) {
        self.name = name
        self.frame = frame
    }
}

/// One row as the driver reads it.
package struct SuiteRowState: Sendable, Equatable {
    /// The row view's identity in this process: the same while the table keeps that view for the row, another once the
    /// row is made again.
    package let view: String
    /// How many times that view was configured.
    package let configurations: Int
    /// The row's label, as assistive tools read it.
    package let label: String
    /// The kind of cell it is (its reuse identifier).
    package let kind: String
    /// Whether it draws text lines.
    package let textDrawn: Bool
    /// The lines the row draws outside its message text (a quiet row's sentence, a removed message's sentence, names
    /// and times), in the window.
    package let lines: [SuiteDrawnPart]
    /// The marks the row draws (tiles, symbols, fills), in the window.
    package let marks: [SuiteDrawnPart]
    /// The row's views that show a part of the message ("text", "reactions"), in the window, while they show.
    package let parts: [SuiteDrawnPart]
    /// The conversation that owns this row, when the row is in a timeline.
    package let room: String?
    /// The thread that owns this row, when it is in a thread timeline.
    package let thread: String?
    /// The Matrix event shown by this row, when there is one.
    package let event: String?
    /// Whether the message jump's leading flash is drawn on this row.
    package let jumpFlash: Bool

    /// A row's state from its parts.
    package init(
        view: String, configurations: Int, label: String, kind: String, textDrawn: Bool, lines: [SuiteDrawnPart] = [], marks: [SuiteDrawnPart] = [],
        parts: [SuiteDrawnPart] = [], room: String? = nil, thread: String? = nil, event: String? = nil, jumpFlash: Bool = false
    ) {
        self.view = view
        self.configurations = configurations
        self.label = label
        self.kind = kind
        self.textDrawn = textDrawn
        self.lines = lines
        self.marks = marks
        self.parts = parts
        self.room = room
        self.thread = thread
        self.event = event
        self.jumpFlash = jumpFlash
    }
}

/// A picture laid over part of a window that shows rows as they were drawn when it was taken (the conversation pane's
/// picture while the window switches conversations): the driver reads the rows it shows in place of the views it
/// covers, as the screen shows them.
@MainActor
package protocol SuiteRowsPicture: NSView {
    /// The rows the picture shows, as `SuiteRows.rows(under:in:)` read them when it was taken.
    var pictured: [[String: Any]] { get }
}

/// The driver's reads of drawn rows: `rows <pid>` answers every row the windows show now, one JSON line each;
/// `rows-record <pid> start` reads them at every tick of a 60 Hz timer on the main run loop (in every mode, the rate of
/// a test copy's timer frames, `FABRIC_SUITE_FRAMES=timer`), and `rows-record <pid> stop` answers the reads, one JSON
/// line per tick with the tick's number, its time since the start in seconds and its rows, and stops. A recording ends
/// by itself after `limit` ticks. Each row: the view's identity and configure count, its label, its cell kind, whether
/// it draws text, its frame in its window (x, y, width, height), whether its list shows it, and the lines and marks it
/// draws with their frames in the window (`lines`: text and frame; `marks`: shape and frame), so a row can judge where a
/// drawn part sits against another (the owner's report of 2026-11-17: a removed message's sentence at the top of its
/// tile, not centred beside it).
///
/// A real-app row reads from it that a send leaves every other row's view, configuration and frame alone in every
/// frame, and that the sent message is one row with its text drawn throughout (owner 2026-11-17).
@MainActor
package enum SuiteRows {
    /// The ticks a recording keeps at most: a minute of frames, after which its timer stops by itself, so a recording a
    /// row never stopped (it failed before its `stop`) costs the copy nothing after that minute. A test may lower it.
    static var limit = 3_600
    /// The recording asked for last, running or stopped by its limit; nil once `stop` answered it.
    private static var recording: Recording?

    /// Whether a recording's timer is running now.
    package static var isRecording: Bool {
        recording?.isRunning ?? false
    }

    /// One tick of the running recording now, as its timer gives them (tests step the recording with it, never with the
    /// clock).
    static func tick() {
        recording?.tickNow()
    }

    /// Counts a view's draw pass while a suite recording is running. Production windows have no recorder.
    package static func noteDraw(_ name: String) {
        recording?.noteDraw(name)
    }

    /// Counts a page's layout pass while an acceptance frame recording is running.
    package static func noteLayout(_ name: String) {
        recording?.noteLayout(name)
    }

    /// The rows `windows` show now, as JSON objects. A view a picture of rows covers (`SuiteRowsPicture`) reads as the
    /// rows of its picture.
    static func rows(in windows: [NSWindow]) -> [[String: Any]] {
        windows.flatMap { window in
            window.contentView.map { rows(under: $0, in: window) } ?? []
        }
    }

    /// The text view drawing the event in a conversation's timeline.
    static func bodyView(of event: String, in windows: [NSWindow]) -> NSView? {
        var pending = windows.compactMap(\.contentView)
        while let view = pending.popLast() {
            if view.isHidden { continue }
            if let row = view as? any SuiteDrawnRow, let state = row.suiteRowState,
                state.event == event, state.room != nil, state.thread == nil, let body = row.suiteBodyView
            {
                return body
            }
            pending.append(contentsOf: view.subviews)
        }
        return nil
    }

    /// The rows `top` and the views inside it show now in `window`, the window it is in, as JSON objects.
    package static func rows(under top: NSView, in window: NSWindow) -> [[String: Any]] {
        var found: [[String: Any]] = []
        var pending: [NSView] = [top]
        while let view = pending.popLast() {
            if view.isHidden {
                continue
            }
            if let row = view as? any SuiteDrawnRow, let state = row.suiteRowState {
                found.append(entry(of: row, state: state, in: window))
                continue
            }
            let picture = view.subviews.last { !$0.isHidden && $0 is any SuiteRowsPicture } as? any SuiteRowsPicture
            if let picture {
                found.append(contentsOf: picture.pictured)
                continue
            }
            pending.append(contentsOf: view.subviews)
        }
        return found
    }

    /// How every table the windows hold has its loaded row views on their rows, one JSON object a table: its class, its
    /// accessibility label, how many row views are loaded, how many are off their row's rectangle (`rect(ofRow:)`, by
    /// more than half a point in x, y, width or height), the largest such offset in points, and its window. A row view
    /// off its row is drawn where its row is not: the owner's report of 2026-11-16, a blank band and the newest message
    /// drawn below the end of the conversation after an update above the rows on screen (TimelineTableView,
    /// `placeRowViews`). No line carries a "label" key, so a reader of the rows' lines never takes one for a row.
    static func placements(in windows: [NSWindow]) -> [[String: Any]] {
        /// The tables' lines, in the windows' order.
        var found: [[String: Any]] = []
        for window in windows {
            guard let content = window.contentView else {
                continue
            }
            /// The views left to visit.
            var pending: [NSView] = [content]
            while let view = pending.popLast() {
                if view.isHidden {
                    continue
                }
                if let table = view as? NSTableView {
                    found.append(placement(of: table, in: window))
                }
                pending.append(contentsOf: view.subviews)
            }
        }
        return found
    }

    /// The accessibility label of the search field's suggestions list, the panel `panels` reads (today's
    /// `SearchPanelView` carries it).
    static let suggestionsList = "Search suggestions"

    /// The search suggestions panels `windows` show now, one JSON object each: its frame in its window, its window, and
    /// its rows, each a view in it with the row role that shows (its accessibility label and its frame in the window), in
    /// the views' order. A panel is a view with the list role and the label `suggestionsList`; a hidden one is not read.
    /// The panels' own views are not changed for the read: both mark their rows with the row role and a spoken label (the
    /// owner's report of 2026-11-18: the panel flickers with each letter typed, read per frame by row H21).
    static func panels(in windows: [NSWindow]) -> [[String: Any]] {
        /// The panels found, in the windows' order.
        var found: [[String: Any]] = []
        for window in windows {
            guard let content = window.contentView else {
                continue
            }
            /// The views left to visit.
            var pending: [NSView] = [content]
            while let view = pending.popLast() {
                if view.isHidden {
                    continue
                }
                if view.accessibilityRole() == .list, view.accessibilityLabel() == suggestionsList {
                    found.append(panel(view, in: window))
                    continue
                }
                pending.append(contentsOf: view.subviews)
            }
        }
        return found
    }

    /// One shown panel's object: its frame, its window and its shown rows.
    private static func panel(_ panel: NSView, in window: NSWindow) -> [String: Any] {
        /// The panel's rows, in the views' order.
        var rows: [[String: Any]] = []
        /// The views left to visit, deepest last, so the rows come in the order the panel holds them.
        var pending: [NSView] = panel.subviews.reversed()
        while let view = pending.popLast() {
            if view.isHidden {
                continue
            }
            if view.accessibilityRole() == .row {
                rows.append(["label": view.accessibilityLabel() ?? "", "frame": rounded(view.convert(view.bounds, to: nil))])
                continue
            }
            pending.append(contentsOf: view.subviews.reversed())
        }
        return ["frame": rounded(panel.convert(panel.bounds, to: nil)), "window": window.windowNumber, "rows": rows]
    }

    /// One table's placement object.
    static func placement(of table: NSTableView, in window: NSWindow) -> [String: Any] {
        /// The loaded row views.
        var loaded = 0
        /// Those off their rows.
        var off = 0
        /// The largest offset, in points.
        var largest: CGFloat = 0
        // A plain loop, no closure over the counters (a closure capturing mutated variables crashed Swift 6.4's
        // emit-module in Sources targets).
        for row in 0..<table.numberOfRows {
            guard let view = table.rowView(atRow: row, makeIfNecessary: false) else {
                continue
            }
            loaded += 1
            /// The row's rectangle in the table.
            let rect = table.rect(ofRow: row)
            /// Where its view is.
            let frame = view.frame
            /// How far the view is from its row, the largest of x, y, width and height.
            let offset = max(abs(frame.minX - rect.minX), abs(frame.minY - rect.minY), abs(frame.width - rect.width), abs(frame.height - rect.height))
            if offset > 0.5 {
                off += 1
            }
            largest = max(largest, offset)
        }
        /// The list's scroll view, or the table, whose place on screen the row judges.
        let list: NSView = table.enclosingScrollView ?? table
        return [
            "table": String(describing: type(of: table)), "tableLabel": table.accessibilityLabel() ?? "", "loaded": loaded, "off": off,
            "largest": (Double(largest) * 10).rounded() / 10, "window": window.windowNumber,
            "frame": rounded(list.convert(list.bounds, to: nil)), "shownFrame": rounded(shownFrame(of: list, in: window)),
        ]
    }

    /// Where `view` is drawn across this frame: its frame in its window, moved along x by how far Core Animation's
    /// presentation of its layer and of every enclosing view's layer stands from the model (a slide in progress), and as
    /// wide as its layer's presentation (a width in progress). The model frame when nothing animates.
    static func shownFrame(of view: NSView, in window: NSWindow) -> NSRect {
        var frame = view.convert(view.bounds, to: nil)
        guard let content = window.contentView else {
            return frame
        }
        for step in chain(from: content, to: view) {
            if let layer = step.layer, let shown = layer.presentation() {
                frame.origin.x += shown.position.x - layer.position.x
                if step === view {
                    frame.size.width = shown.bounds.width
                }
            }
        }
        return frame
    }

    /// The views from `top` down to `target` through `subviews`, both included; empty when `target` is not under `top`.
    static func chain(from top: NSView, to target: NSView) -> [NSView] {
        /// The views left to visit, each with the views above it.
        var pending: [(view: NSView, above: [NSView])] = [(top, [])]
        while let next = pending.popLast() {
            let path = next.above + [next.view]
            if next.view === target {
                return path
            }
            for child in next.view.subviews {
                pending.append((child, path))
            }
        }
        return []
    }

    /// Every layer under `windows`' content views that carries an animation now, as "its view's class or the layer's
    /// class: its animation keys", so a row can tell a slide, a fade or a picture laid over the window from a still frame.
    static func animating(in windows: [NSWindow]) -> [String] {
        var found: [String] = []
        for window in windows {
            guard let root = window.contentView?.layer else {
                continue
            }
            /// The layers left to visit.
            var pending: [CALayer] = [root]
            while let layer = pending.popLast() {
                if let keys = layer.animationKeys(), !keys.isEmpty {
                    let owner = layer.delegate.map { String(describing: type(of: $0)) } ?? String(describing: type(of: layer))
                    found.append("\(owner): \(keys.sorted().joined(separator: ","))")
                }
                pending.append(contentsOf: layer.sublayers ?? [])
            }
        }
        return found
    }

    /// One row's JSON object.
    private static func entry(of row: NSView, state: SuiteRowState, in window: NSWindow) -> [String: Any] {
        /// The row's frame in its window.
        let frame = row.convert(row.bounds, to: nil)
        /// The visible part of its list in the window, if it scrolls (a plain statement: an `if let` inside an `if`
        /// expression here crashed the compiler's emit-module, Swift 6.4).
        let clipFrame = row.enclosingScrollView.map { $0.contentView.convert($0.contentView.bounds, to: nil) }
        /// Whether its list shows it now.
        let shown = clipFrame?.intersects(frame) ?? true
        /// The row's geometry and presentation, with its Matrix identities when present.
        var read: [String: Any] = [
            "view": state.view, "configurations": state.configurations, "label": state.label, "kind": state.kind, "text": state.textDrawn,
            "frame": [frame.minX, frame.minY, frame.width, frame.height].map { (Double($0) * 10).rounded() / 10 }, "shown": shown,
            "window": window.windowNumber, "lines": state.lines.map { part(text: $0) }, "marks": state.marks.map { part(shape: $0) },
            "parts": state.parts.map { part(named: $0) },
        ]
        read["viewport"] = clipFrame.map(rounded)
        read["room"] = state.room
        read["thread"] = state.thread
        read["event"] = state.event
        if state.jumpFlash { read["jumpFlash"] = true }
        return read
    }

    /// A drawn line's JSON object.
    private static func part(text part: SuiteDrawnPart) -> [String: Any] {
        ["text": part.name, "frame": rounded(part.frame)]
    }

    /// A part view's JSON object.
    private static func part(named part: SuiteDrawnPart) -> [String: Any] {
        ["name": part.name, "frame": rounded(part.frame)]
    }

    /// A drawn mark's JSON object.
    private static func part(shape part: SuiteDrawnPart) -> [String: Any] {
        ["shape": part.name, "frame": rounded(part.frame)]
    }

    /// `frame` as x, y, width and height to a tenth of a point.
    private static func rounded(_ frame: NSRect) -> [Double] {
        [frame.minX, frame.minY, frame.width, frame.height].map { (Double($0) * 10).rounded() / 10 }
    }

    /// `rows-record start [pictures|surfaces]` and `stop`.
    static func record(_ argument: String?, _ option: String? = nil, windows: @escaping @MainActor @Sendable () -> [NSWindow]) -> SuiteDriverCommands.Answer {
        switch (argument, option) {
        case ("start", nil), ("start", "pictures"), ("start", "surfaces"):
            recording?.stop()
            recording = Recording(windows: windows, pictures: option == "pictures", surfaces: option == "surfaces")
            return .done("recording\n")
        case ("stop", nil):
            guard let running = recording else {
                return .failed(3, "no recording runs")
            }
            recording = nil
            running.stop()
            return .done(running.lines())
        default:
            return .failed(64, "usage: axdrive rows-record <pid> start [pictures|surfaces]|stop")
        }
    }

    /// The JSON line of `object`.
    static func line(_ object: Any) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]), let text = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return text
    }

    /// One recording: a timer reading the rows at every tick.
    @MainActor
    private final class Recording {
        /// The reads, in tick order.
        private var ticks: [[String: Any]] = []
        /// The timer.
        private var timer: Timer?
        /// The draw passes recorded by named views, cumulative for this recording.
        private var draws: [String: Int] = [:]
        /// The layout passes recorded by named views, cumulative for this recording.
        private var layouts: [String: Int] = [:]
        /// When it started (a diagnostic reading of real time: reported, never compared).
        private let started = Stopwatch.start()
        /// The windows it reads.
        private let windows: @MainActor @Sendable () -> [NSWindow]
        /// Whether each tick reads the windows' pictures too.
        private let pictures: Bool
        /// Whether each tick reads the windows' drawn surfaces too (`SuiteSurfaces`).
        private let surfaces: Bool

        /// Starts reading `windows`' rows, and their pictures when `pictures` or their surfaces when `surfaces`, at
        /// every tick.
        init(windows: @escaping @MainActor @Sendable () -> [NSWindow], pictures: Bool, surfaces: Bool) {
            /// The windows each tick reads.
            self.windows = windows
            self.pictures = pictures
            self.surfaces = surfaces
            /// The 60 Hz timer on the main run loop, in every mode.
            let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { _ in
                // The current recording's tick: a recording replaced by a new start has had its timer invalidated.
                MainActor.assumeIsolated {
                    SuiteRows.tick()
                }
            }
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
            tick(windows())
        }

        /// One tick now.
        func tickNow() {
            guard isRunning else {
                return
            }
            tick(windows())
        }

        /// Records one draw of a named view while the timer is running.
        func noteDraw(_ name: String) {
            if isRunning {
                draws[name, default: 0] += 1
            }
        }

        /// Records one layout of a named view while the timer is running.
        func noteLayout(_ name: String) {
            if isRunning {
                layouts[name, default: 0] += 1
            }
        }

        /// Reads the rows once.
        private func tick(_ windows: [NSWindow]) {
            guard ticks.count < SuiteRows.limit else {
                stop()
                return
            }
            var read: [String: Any] = [
                "tick": ticks.count, "at": started.elapsed().milliseconds.rounded() / 1_000, "rows": SuiteRows.rows(in: windows),
                "tables": SuiteRows.placements(in: windows), "panels": SuiteRows.panels(in: windows), "animating": SuiteRows.animating(in: windows),
                "draws": draws, "layouts": layouts,
            ]
            if pictures {
                read["pictures"] = SuitePictures.pictures(in: windows, colour: false)
            }
            if surfaces {
                read["surfaces"] = SuiteSurfaces.surfaces(in: windows)
            }
            ticks.append(read)
            if ticks.count >= SuiteRows.limit {
                stop()
            }
        }

        /// Whether its timer still runs.
        var isRunning: Bool {
            timer != nil
        }

        /// Stops the timer.
        func stop() {
            timer?.invalidate()
            timer = nil
        }

        /// The reads as JSON lines.
        func lines() -> String {
            ticks.map(SuiteRows.line).joined(separator: "\n") + "\n"
        }
    }
}
