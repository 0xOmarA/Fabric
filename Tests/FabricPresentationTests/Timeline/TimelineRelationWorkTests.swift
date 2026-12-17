import FabricCore
import FabricPresentation
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Foundation
import Testing

/// Reading an ordinary page should not look up four empty relations on each message.
/// Edits, reactions and replies can arrive for any of those same messages in the next commit.
@Suite(.scratchDirectory)
struct TimelineRelationWorkTests {
    @Test func aPageSharesTheRelationChecksWithinOneSnapshotOnly() async throws {
        let room = try RoomId("!proofs:example.org")
        let store = try await PresentationStore.make()
        try await store.join(room, name: "Proofs", members: [PresentationStore.alice, PresentationStore.bob])
        let messages = (1...100).map { number in
            TestMessage("$post\(number)", in: room, body: "Proof \(number)", at: 1_700_000_100_000 + Int64(number))
        }
        try await store.sync(messages)
        let formatter = TimeFormatter(calendar: Calendar(identifier: .gregorian), locale: Locale(identifier: "en_US_POSIX"))
        let query = TimelineParameters(room: room, thread: .main, anchor: .liveEnd, rows: .page, formatter: formatter)
        let definition = TimelineDefinition(own: PresentationStore.own)
        let work = StoreReadWork.of(store.store.paths.store)

        let before = work.reading
        let first = try await store.readers.read { snapshot throws(StoreFailure) in
            try definition.read(query, in: snapshot)
        }
        let spent = work.reading - before
        try await store.sync([
            .edit("$edit", of: "$post91", in: room, body: "Final proof", at: 1_700_000_200_000),
            .reaction("$like", to: "$post92", key: "🌱", in: room, from: PresentationStore.bob, at: 1_700_000_200_001),
            TestMessage(
                "$reply", in: room, from: PresentationStore.bob,
                content: #"{"msgtype":"m.text","body":"Good to go","m.relates_to":{"rel_type":"m.thread","event_id":"$post93","is_falling_back":true,"m.in_reply_to":{"event_id":"$post93"}}}"#,
                at: 1_700_000_200_002),
        ])
        let next = try await store.readers.read { snapshot throws(StoreFailure) in
            try definition.read(query, in: snapshot)
        }
        await store.release()

        #expect(first.value.rows.count == 100)
        #expect(spent.statements < 300, "A page of 100 messages ran \(spent.statements) statements")
        var events: [String: SourceEvent] = [:]
        for row in next.value.rows {
            if case .event(let event) = row.content { events[event.id.rawValue] = event }
        }
        let shown = definition.build(next.value, parameters: query, prior: .nothingShown)
        let edited = shown.items.first { $0.shownEvent?.rawValue == "$post91" }
        guard edited?.content.messageItem?.header.edit == .edited else {
            Issue.record("The effective edit was missing from the next page")
            return
        }
        #expect(events["$post92"]?.reactions.map(\.key) == ["🌱"])
        guard case .summary? = events["$post93"]?.thread else {
            Issue.record("The thread summary was missing from the root")
            return
        }
        #expect(events["$reply"]?.assignment == .thread(root: try EventId("$post93")))
        #expect(events["$post94"]?.assignment == .main)
    }
}
