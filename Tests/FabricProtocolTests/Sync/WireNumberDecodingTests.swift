import Testing

import FabricCore
import FabricJSON
import FabricProtocol

/// Numbers a hostile or broken server sends are brought into range where they are decoded (hostile-input audit A10):
/// counts into 0 to a billion, an event's timestamp into 1970 to 9999, a receipt's timestamp outside it unknown.
struct WireNumberDecodingTests {
    /// The largest and smallest `Int64` a server can put in a count.
    static let extremes = (max: "9223372036854775807", min: "-9223372036854775808")

    /// Unread counts and member counts of `Int64.max` become the ceiling, negative ones zero, so a sum of them cannot
    /// overflow (the Dock badge once stopped the app at every launch on such a count).
    @Test func roomCountsAreClampedWhereTheyAreDecoded() throws {
        // Arrange
        let unread = try JSONFixture.view(#"{"highlight_count":\#(Self.extremes.max),"notification_count":-4}"#)
        let summary = try JSONFixture.view(
            #"{"m.joined_member_count":\#(Self.extremes.max),"m.invited_member_count":\#(Self.extremes.min)}"#)

        // Act
        let counts = try UnreadNotificationCounts(json: unread)
        let hints = try RoomSummaryHints(json: summary)

        // Assert
        #expect(counts.highlightCount == .present(WireNumber.countCeiling))
        #expect(counts.notificationCount == .present(0))
        #expect(hints.joinedMemberCount == .present(WireNumber.countCeiling))
        #expect(hints.invitedMemberCount == .present(0))
    }

    /// An event's `origin_server_ts` at either end of `Int64` is kept, pinned to the window's edge, so two such events
    /// can be compared and subtracted; a time inside the window is kept as sent.
    @Test(arguments: [
        (Self.extremes.max, WireNumber.timestampWindow.upperBound), (Self.extremes.min, WireNumber.timestampWindow.lowerBound),
        ("1700000000000", 1_700_000_000_000),
    ])
    func eventTimestampOutsideTheWindowIsPinnedToItsEdge(sent: String, kept: Int64) throws {
        // Arrange
        let view = try JSONFixture.view(
            #"{"event_id":"$e","type":"m.room.message","sender":"@a:fabric.test","origin_server_ts":\#(sent),"content":{}}"#)

        // Act
        let decoded = TimelineEvent.decode(view, room: .container(try RoomId("!r:fabric.test")))

        // Assert
        let event = try #require(decoded.validValue)
        #expect(event.originServerTimestamp == ServerInstant(milliseconds: kept))
    }

    /// A thread summary's reply count is clamped too.
    @Test func threadReplyCountIsClamped() throws {
        // Arrange
        let view = try JSONFixture.view(
            #"{"latest_event":{},"count":\#(Self.extremes.max),"current_user_participated":false}"#)

        // Act
        let summary = try BundledThreadSummary(json: view)

        // Assert
        #expect(summary.count == WireNumber.countCeiling)
    }

    /// A receipt whose `ts` is outside the window keeps its event and user, with its time unknown (`invalid`), never a
    /// time no calendar can show.
    @Test func receiptTimestampOutsideTheWindowIsUnknown() throws {
        // Arrange
        let content = try EventContentView(
            try JSONFixture.view(#"{"$m":{"m.read":{"@a:fabric.test":{"ts":\#(Self.extremes.max)},"@b:fabric.test":{"ts":5}}}}"#))

        // Act
        let entries = ReceiptEntry.entries(of: content).compactMap(\.validValue)

        // Assert
        let byUser = Dictionary(uniqueKeysWithValues: entries.map { ($0.user.rawValue, $0.timestamp.value) })
        #expect(entries.count == 2)
        #expect(byUser["@a:fabric.test"] == .some(nil))
        #expect(byUser["@b:fabric.test"] == .some(ServerInstant(milliseconds: 5)))
    }
}
