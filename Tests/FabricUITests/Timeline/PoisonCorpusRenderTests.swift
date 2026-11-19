import AppKit
import FabricCore
import FabricPresentation
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestServer
import FabricUI
import Testing

/// C97 at the view (ES 1.7.9, 1.8.5): poison events cannot break the room as the production timeline view shows it.
/// The first 300 events of the seeded corpus (`PoisonCorpus`: every family thirty times, 1,000-deep markup three times,
/// a 40,000-character body, contents that fail their schema, unknown types, media with contradictory metadata) are
/// stored in one sync, and `TimelineViewController` in a window never ordered on screen, its frames driven by hand, is
/// scrolled a screen at a time from the live end to the room's oldest stored event, moving its window through the
/// store as a reader scrolling back does. The row builder's part of C97 is `PoisonCorpusRowTests`
/// (FabricPresentationTests); this is the view's: layout, measured heights and VoiceOver labels.
@MainActor
@Suite(.scratchDirectory)
struct PoisonCorpusRenderTests {
    /// The room.
    static let room = try! RoomId("!poison:example.org")
    /// The corpus prefix the test stores: more than two windows of the timeline model.
    static let count = 300

    /// Every one of the 300 events is configured as a row view, never twice in one table, with a height and a VoiceOver label, an
    /// unsupported row exactly when its content fails its schema or its type is unknown, and the view asks for older
    /// rows on its own until the window's older edge is no longer a stored row.
    @Test func everyEventOfAThreeHundredEventPoisonCorpusRendersAsOneLabelledRowOfItsKindScrollingToTheStart() async throws {
        // Arrange
        let corpus = PoisonCorpus.events(count: Self.count)
        let store = try await ListsStore.make()
        try await store.join(Self.room, name: "Poison", members: [ListsStore.alice])
        try await store.sync(
            corpus.enumerated().map { index, event in
                ListsMessage(
                    "$poison\(index)", in: Self.room, from: ListsStore.alice, type: event.type, content: event.content,
                    at: 1_700_000_000_000 + Int64(index))
            })
        let window = TimelineWindow(store: store)
        let model = await window.show(Self.room)
        await Self.settle(window, model)

        // Act
        var rendered = Self.loadedRows(of: window)
        var repeated = Self.repeatedEvents(in: window)
        var stalled = false
        var moves = 0
        while Self.older(of: model) == .stored, moves < Self.count {
            let asked = window.timeline.statistics.olderRequests
            Self.scrollUpward(window, recording: &rendered)
            if window.timeline.statistics.olderRequests == asked, model.queryTasks <= 1, Self.showsTheModel(window, model) {
                stalled = true
                break
            }
            await Self.settle(window, model)
            rendered.merge(Self.loadedRows(of: window)) { _, new in new }
            repeated += Self.repeatedEvents(in: window)
            moves += 1
        }
        Self.scrollUpward(window, recording: &rendered)
        let older = Self.older(of: model)
        window.close()
        await store.release()

        // Assert
        #expect(!stalled)
        #expect(moves >= 1)
        #expect(older != .stored)
        let expected = Set((0..<Self.count).map { "$poison\($0)" })
        #expect(Set(rendered.keys) == expected)
        let wrongKind = corpus.indices.filter { index in
            guard let row = rendered["$poison\(index)"] else {
                return false
            }
            return row.isUnsupported != (corpus[index].expectation == .unsupported)
        }
        #expect(wrongKind.isEmpty, "\(wrongKind.prefix(5))")
        let flat = rendered.filter { $0.value.height <= 0 }.keys.sorted()
        #expect(flat.isEmpty, "\(flat.prefix(5))")
        let unlabelled = rendered.filter { $0.value.label.isEmpty }.keys.sorted()
        #expect(unlabelled.isEmpty, "\(unlabelled.prefix(5))")
        #expect(repeated == 0)
    }

    /// How many of the table's displayed event rows repeat an event shown above them in the same table.
    private static func repeatedEvents(in window: TimelineWindow) -> Int {
        var shown: Set<String> = []
        var repeated = 0
        for item in window.timeline.displayed {
            if case .item(.event(let event)) = item.id, !shown.insert(event.rawValue).inserted {
                repeated += 1
            }
        }
        return repeated
    }

    /// Waits until the model's reads are handed back and the view shows the model's rows with no frame wanted: a read
    /// ends in the model's application, whose change asks the view for a frame, and the view's off-main measuring of new
    /// rows asks for the frame that applies them, so every wait here ends on a frame the production code requested.
    private static func settle(_ window: TimelineWindow, _ model: TimelineModel) async {
        await model.untilQueryRunning(atMost: 1)
        await window.run { showsTheModel(window, model) && window.scheduler.state == .paused }
    }

    /// Whether the table shows exactly the model's rows.
    private static func showsTheModel(_ window: TimelineWindow, _ model: TimelineModel) -> Bool {
        window.timeline.displayed.map(\.id) == model.rows.map(\.id)
    }

    /// The window model's older edge once its read is applied.
    private static func older(of model: TimelineModel) -> OlderHistory? {
        guard case .loaded(let loaded) = model.content else {
            return nil
        }
        return loaded.output.older
    }

    /// Scrolls from the viewport's position to the table's top a screen at a time, recording every loaded event row
    /// view after each move; near the top the view asks the model for older rows by itself.
    private static func scrollUpward(_ window: TimelineWindow, recording rendered: inout [String: PoisonRenderedRow]) {
        guard let clip = window.timeline.view.subviews.compactMap({ $0 as? NSScrollView }).first?.contentView else {
            return
        }
        var y = clip.documentVisibleRect.minY
        while true {
            clip.scroll(to: NSPoint(x: 0, y: max(y, 0)))
            window.layout()
            rendered.merge(loadedRows(of: window)) { _, new in new }
            guard y > 0 else {
                return
            }
            y -= max(clip.bounds.height, 1)
        }
    }

    /// Every loaded event row view of the table: its event, what it shows, its height and what VoiceOver reads for it.
    private static func loadedRows(of window: TimelineWindow) -> [String: PoisonRenderedRow] {
        var rows: [String: PoisonRenderedRow] = [:]
        for view in window.rowViews().values {
            guard let item = view.item, case .item(.event(let event)) = item.id else {
                continue
            }
            rows[event.rawValue] = PoisonRenderedRow(content: item.content, height: view.frame.height, label: view.accessibilityLabel() ?? "")
        }
        return rows
    }
}

/// One event row as the table configured it.
struct PoisonRenderedRow {
    /// What it showed.
    let content: TimelineItemContent
    /// Its height in points.
    let height: CGFloat
    /// What VoiceOver reads for it.
    let label: String

    /// Whether it showed an unsupported row.
    var isUnsupported: Bool {
        if case .unsupported = content { true } else { false }
    }
}
