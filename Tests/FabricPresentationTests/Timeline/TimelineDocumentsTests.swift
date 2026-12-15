import FabricCore
import FabricProtocol
import FabricRichText
import FabricTestScratchTesting
import Testing

@testable import FabricPresentation

@MainActor
@Suite(.scratchDirectory)
struct TimelineDocumentsTests {
    @Test func aReactionReusesTheParseAndAnEditReplacesIt() async throws {
        // Arrange
        let store = try await PresentationStore.make()
        let room = try RoomId("!press:example.org")
        try await store.join(room, name: "Press", members: [PresentationStore.alice])
        let original = #"{"msgtype":"m.text","body":"Cover","format":"org.matrix.custom.html","formatted_body":"<b>Cover</b>"}"#
        let revised = #"{"msgtype":"m.text","body":"Cover","format":"org.matrix.custom.html","formatted_body":"<i>Cover</i>"}"#
        let edit = #"{"msgtype":"m.text","body":"* Cover","m.relates_to":{"rel_type":"m.replace","event_id":"$cover"},"m.new_content":\#(revised)}"#
        try await store.sync([TestMessage("$cover", in: room, from: PresentationStore.alice, content: original, at: 1_700_000_100_000)])
        let warm = WarmTimelines()
        let frames = TestFrames()
        let model = TimelineModel(context: store.timelineContext(frames: frames, warm: warm), room: room, thread: .main)
        let timeline = TimelineProbe(model: model, frames: frames)
        await frames.run { model.statistics.applications == 1 }

        // Act
        try await store.sync([.reaction("$like", to: "$cover", key: "👍", in: room, from: PresentationStore.me, at: 1_700_000_200_000)])
        await timeline.nextWindow()
        let reacted = timeline.content(of: "$cover")?.messageItem
        let afterReaction = warm.documents.parseCount
        try await store.sync([TestMessage("$edit", in: room, from: PresentationStore.alice, content: edit, at: 1_700_000_300_000)])
        await timeline.nextWindow()
        let edited = timeline.content(of: "$cover")?.messageItem
        await store.release()

        // Assert
        #expect(afterReaction == 1)
        #expect(reacted?.document == RichContent.document(html: "<b>Cover</b>"))
        #expect(reacted?.header.reactions.count == 1)
        #expect(warm.documents.parseCount == 2)
        #expect(edited?.header.edit == .edited)
        #expect(edited?.document == RichContent.document(html: "<i>Cover</i>"))
    }

    @Test func theFallbackAndCanonicalSpellingStayCurrent() throws {
        // Arrange
        let event = try EventId("$draft")
        let documents = TimelineDocuments()
        var message = RoomMessageContent(body: "before", kind: .text(TextMessage(formatted: FormattedBody(format: .customHTML, body: "<p></p>"))))

        // Act
        let first = RichContent.document(for: message) { documents.document(html: $0, for: event) }
        message.body = "after"
        let second = RichContent.document(for: message) { documents.document(html: $0, for: event) }
        let fallbackParses = documents.parseCount
        _ = documents.document(html: "<b>café</b>", for: event)
        _ = documents.document(html: "<b>cafe\u{301}</b>", for: event)

        // Assert
        #expect(fallbackParses == 1)
        #expect(first == RichContent.document(plainBody: "before"))
        #expect(second == RichContent.document(plainBody: "after"))
        #expect(documents.parseCount == 3)
    }

    @Test func recentDocumentsRespectCountAndInputLimits() throws {
        // Arrange
        let one = try EventId("$one")
        let two = try EventId("$two")
        let three = try EventId("$three")
        let documents = TimelineDocuments(byteLimit: 12, countLimit: 2)

        // Act
        _ = documents.document(html: "first", for: one)
        _ = documents.document(html: "second", for: two)
        _ = documents.document(html: "first", for: one)
        _ = documents.document(html: "third", for: three)
        _ = documents.document(html: "first", for: one)
        let afterCount = documents.parseCount
        _ = documents.document(html: "a new body", for: three)
        _ = documents.document(html: "first", for: one)
        let afterBytes = documents.parseCount
        _ = documents.document(html: "too many bytes", for: two)
        _ = documents.document(html: "too many bytes", for: two)

        // Assert
        #expect(afterCount == 3)
        #expect(afterBytes == 5)
        #expect(documents.parseCount == 7)
    }
}
