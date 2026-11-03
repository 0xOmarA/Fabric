import FabricCore
import FabricPresentation
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestServer
import Foundation
import Testing

/// C97 at the row builder (ES 1.7.9): poison events cannot break the room. The first 200 events of the seeded corpus
/// (`PoisonCorpus`: every family twenty times, 1,000-deep markup twice, a 40,000-character body, contents that fail
/// their schema, unknown types, media with contradictory metadata) are stored in one sync, and the production timeline
/// model is scrolled from the live end to the room's oldest stored event: every event becomes exactly one row, an
/// unsupported row exactly when its content fails its schema or its type is unknown, and a message or media row
/// otherwise; no window shows an event twice.
@MainActor
@Suite(.scratchDirectory)
struct PoisonCorpusRowTests {
    /// The room.
    static let room = try! RoomId("!poison:example.org")
    /// The corpus prefix the test stores.
    static let count = 200

    /// Each of the 200 events is shown once as the row its family calls for.
    @Test func everyEventOfATwoHundredEventPoisonCorpusBuildsTheOneRowItsFamilyCallsFor() async throws {
        // Arrange
        let corpus = PoisonCorpus.events(count: Self.count)
        let store = try await PresentationStore.relationsOnly()
        try await store.join(Self.room, name: "Poison", members: [PresentationStore.alice])
        try await store.sync(
            corpus.enumerated().map { index, event in
                TestMessage(
                    "$poison\(index)", in: Self.room, from: PresentationStore.alice, type: event.type, extra: "", content: event.content,
                    at: 1_700_000_000_000 + Int64(index))
            })
        let frames = TestFrames()
        let model = TimelineModel(context: store.timelineContext(frames: frames), room: Self.room, thread: .main)
        await frames.run { model.statistics.applications == 1 }

        // Act
        var seen: [String: TimelineItemContent] = [:]
        var repeated = 0
        var older = Self.older(of: model)
        repeated += Self.collect(model.rows, into: &seen)
        for step in 2...(Self.count / 100 + 2) where older == .stored {
            model.loadOlder()
            await frames.run { model.statistics.applications == step }
            repeated += Self.collect(model.rows, into: &seen)
            older = Self.older(of: model)
        }
        await store.release()

        // Assert
        let expected = (0..<Self.count).map { "$poison\($0)" }
        #expect(older != .stored)
        #expect(Set(seen.keys) == Set(expected))
        let wrongKind = corpus.indices.filter { index in
            guard let content = seen["$poison\(index)"] else {
                return false
            }
            let unsupported = if case .unsupported = content { true } else { false }
            return unsupported != (corpus[index].expectation == .unsupported)
        }
        #expect(wrongKind.isEmpty, "\(wrongKind.prefix(5))")
        #expect(repeated == 0)
    }

    /// The model's older edge once its read is applied.
    private static func older(of model: TimelineModel) -> OlderHistory? {
        guard case .loaded(let loaded) = model.content else {
            return nil
        }
        return loaded.output.older
    }

    /// Records the content of every event row of `rows` and returns how many of the window's event rows repeat an event
    /// shown earlier in the same window.
    private static func collect(_ rows: [TimelineItem], into seen: inout [String: TimelineItemContent]) -> Int {
        var window: Set<String> = []
        var repeated = 0
        for row in rows {
            guard case .item(.event(let event)) = row.id else {
                continue
            }
            if !window.insert(event.rawValue).inserted {
                repeated += 1
            }
            seen[event.rawValue] = row.content
        }
        return repeated
    }
}
