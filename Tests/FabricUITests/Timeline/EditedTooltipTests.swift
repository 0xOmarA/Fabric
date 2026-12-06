import AppKit
import FabricComponents
import FabricCore
import FabricPresentation
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import Testing

@testable import FabricUI

/// "(edited)" carries Slack's tooltip naming when the edit was sent, to the minute; an unedited message has none.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct EditedTooltipTests {
    /// The room.
    static let room = try! RoomId("!edited:example.org")
    /// The first message's time.
    static let base: Int64 = 1_699_950_000_000

    /// Alice's message, edited five minutes later, and her message never edited.
    static func events() -> [ListsMessage] {
        [
            ListsMessage("$first", in: room, from: ListsStore.alice, body: "first words", at: base),
            ListsMessage(
                "$edit", in: room, from: ListsStore.alice, type: "m.room.message",
                content: #"{"msgtype":"m.text","body":"* new words","m.new_content":{"msgtype":"m.text","body":"new words"},"m.relates_to":{"rel_type":"m.replace","event_id":"$first"}}"#,
                at: base + 300_000),
            ListsMessage("$plain", in: room, from: ListsStore.alice, body: "plain words", at: base + 600_000),
        ]
    }

    @Test func editedNamesTheEditsTimeToTheMinute() async throws {
        // Arrange
        let store = try await ListsStore.make()
        try await store.join(Self.room, name: "Edited", members: [ListsStore.alice])
        try await store.sync(Self.events())
        let window = TimelineWindow(store: store, manualMotion: true)
        let model = await window.show(Self.room)
        await window.run { model.backward == .idle && window.scheduler.state == .paused }
        _ = MessageContextMenuTests.hostInTheMainWindowsField(window)
        window.layout()
        let edited = try RowPointerTests.rowView("$first", in: window)
        let plain = try RowPointerTests.rowView("$plain", in: window)
        let mark = try #require(edited.editedTipFrame)
        let point = RowPointerTests.middle(of: mark, in: edited)
        PointerPath(window: window.window).move(to: point)

        // Act
        let tip = Tooltips.tooltip(at: point, in: window.window)
        let plainMark = plain.editedTipFrame
        window.close()
        await store.release()

        // Assert
        let calendar = Calendar.autoupdatingCurrent
        let minutes = Date.FormatStyle(locale: Locale(identifier: "en_US"), calendar: calendar, timeZone: calendar.timeZone).hour().minute()
        let words = { (text: String?) in text.map { TranscriptRowTests.withoutIsolates($0).replacingOccurrences(of: "\u{202F}", with: " ") } }
        let editTime = Date(timeIntervalSince1970: Double(Self.base + 300_000) / 1000).formatted(minutes)
        #expect(words(tip?.1.title)?.hasSuffix(words(editTime) ?? "-") == true, "\(String(describing: tip?.1.title))")
        #expect(tip?.1.placement == .above && tip?.1.delay == MotionToken.timeTooltipDelay.seconds)
        #expect(plainMark == nil)
    }
}
