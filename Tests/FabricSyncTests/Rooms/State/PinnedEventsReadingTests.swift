import FabricAPI
import FabricCore
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Testing

/// A room's pinned list as DC reads it (DC 9.11; `m.room.pinned_events.yaml`, `server_notices.md`): the event's order
/// with later copies and malformed entries dropped, each entry's displayability from the one `PinClassifier`, the
/// notices room's active notices apart from its ordinary pins, and the power to edit the list from DC 9.7.
@Suite(.scratchDirectory)
struct PinnedEventsReadingTests {
    /// The room of every test.
    static let room = try! RoomId("!pins:example.org")

    /// The list keeps the order the event gives, drops a later copy of an entry and skips entries that are not event
    /// IDs; stored pins are local with their sender, and a pin the store lacks is unknown for the caller to fetch.
    @Test func pinnedListKeepsEventOrderAndDropsDuplicates() async throws {
        // Arrange
        let fixture = try await PinsFixture.make()
        try await fixture.setState(of: Self.room, pinned: #"["$b", "$a", "$b", 42, "not an id", "$missing"]"#)
        try await fixture.sync(Self.room, [PinsFixture.text("$a"), PinsFixture.text("$b")])

        // Act
        let pins = try await fixture.pins(of: Self.room)

        // Assert
        #expect(pins.entries.map(\.event) == [try EventId("$b"), try EventId("$a"), try EventId("$missing")])
        #expect(pins.entries.map(\.standing) == [
            .local(StoredPin(sender: PinsFixture.alice, originServerTimestamp: 1_700_000_000_000)),
            .local(StoredPin(sender: PinsFixture.alice, originServerTimestamp: 1_700_000_000_000)), .unknown,
        ])
        #expect(pins.unknown == [try EventId("$missing")])
    }

    /// The pinner a pinned row names is whoever sent the room's current pinned list; a room without one has none.
    @Test func pinnerIsTheSenderOfTheCurrentPinnedList() async throws {
        // Arrange
        let fixture = try await PinsFixture.make()
        let unpinned = try RoomId("!nopins:example.org")
        try await fixture.setState(of: Self.room, pinned: #"["$a"]"#)
        try await fixture.setState(of: unpinned, pinned: nil)

        // Act
        let pinners = try await fixture.read { txn throws(StoreFailure) -> [UserId?] in
            try [Self.room, unpinned].map { room throws(StoreFailure) -> UserId? in
                guard case .interned(let nid) = try txn.lookup(room) else {
                    return nil
                }
                return try PinnedEventsReading.pinner(of: nid, in: txn)
            }
        }

        // Assert
        #expect(pinners == [PinsFixture.alice, nil])
    }

    /// In the room tagged `m.server_notice`, a pinned `m.server_notice` message is an active notice, absent from the
    /// ordinary pins, while a pinned `m.text` stays an ordinary pin.
    @Test func serverNoticePinsInTheNoticesRoomAreActiveNoticesNotPins() async throws {
        // Arrange
        let fixture = try await PinsFixture.make()
        try await fixture.setState(of: Self.room, pinned: #"["$notice", "$text"]"#)
        try await fixture.sync(Self.room, [PinsFixture.notice("$notice"), PinsFixture.text("$text")])
        try await fixture.tag(Self.room, ["m.server_notice"])

        // Act
        let pins = try await fixture.pins(of: Self.room)

        // Assert
        #expect(pins.ordinary.map(\.event) == [try EventId("$text")])
        #expect(pins.activeNotices.map(\.event) == [try EventId("$notice")])
        #expect(pins.activeNoticeEvents == [try EventId("$notice")])
    }

    /// Outside the notices room an `m.server_notice` message is ignored (DC 9.9), so its pin is not displayable and never
    /// an active notice.
    @Test func serverNoticeMsgtypeOutsideTheNoticesRoomIsNotDisplayable() async throws {
        // Arrange
        let fixture = try await PinsFixture.make()
        try await fixture.setState(of: Self.room, pinned: #"["$notice"]"#)
        try await fixture.sync(Self.room, [PinsFixture.notice("$notice")])
        try await fixture.tag(Self.room, ["m.favourite"])

        // Act
        let pins = try await fixture.pins(of: Self.room)

        // Assert
        #expect(pins.entries.map(\.standing) == [.notDisplayable(.ignoredServerNotice)])
        #expect(pins.activeNotices.isEmpty)
    }

    /// A redacted pin and a pinned state event are not displayable.
    @Test func redactedPinIsNotDisplayable() async throws {
        // Arrange
        let fixture = try await PinsFixture.make()
        try await fixture.setState(of: Self.room, pinned: #"["$gone", "$pins1-!pins:example.org"]"#)
        try await fixture.sync(Self.room, [PinsFixture.text("$gone")])
        try await fixture.sync(Self.room, [PinsFixture.redaction("$redaction", of: "$gone")])

        // Act
        let pins = try await fixture.pins(of: Self.room)

        // Assert
        #expect(pins.entries.map(\.standing) == [.notDisplayable(.redacted), .notDisplayable(.stateEvent)])
    }

    /// An entry the server answered 404 for (the event loader remembers it for good) is not visible to the user, while
    /// one the server could not answer for now stays unknown, to be fetched again.
    @Test func pinTheServerRefusesIsNotVisibleAndATransientFailureStaysUnknown() async throws {
        // Arrange
        let fixture = try await PinsFixture.make()
        try await fixture.setState(of: Self.room, pinned: #"["$hidden", "$later"]"#)
        fixture.server.script(try EventId("$hidden"), .failure(.rejected(.notFound, status: 404)))
        fixture.server.script(try EventId("$later"), .failure(.serverUnavailable(status: 502)))
        _ = await fixture.fetch(try EventId("$hidden"), in: Self.room)
        _ = await fixture.fetch(try EventId("$later"), in: Self.room)

        // Act
        let pins = try await fixture.pins(of: Self.room)

        // Assert
        #expect(pins.entries.map(\.standing) == [.notDisplayable(.notVisible), .unknown])
    }

    /// The account may edit the pins when its power reaches the level the room's power levels require for the state
    /// event `m.room.pinned_events`: denied at the default 0 against the state default 50, allowed once the event's own
    /// level is 0.
    @Test func mayEditPinsFollowsThePinnedEventsPowerLevel() async throws {
        // Arrange
        let fixture = try await PinsFixture.make()
        try await fixture.setState(of: Self.room, pinned: "[]")
        let below = try await fixture.read { snapshot throws(StoreFailure) in
            try PinnedEventsReading.mayEditPins(as: PinsFixture.me, in: Self.room, snapshot: snapshot)
        }

        // Act
        try await fixture.setState(
            of: Self.room, pinned: "[]", power: #"{"users":{"@alice:example.org":100},"events":{"m.room.pinned_events":0}}"#)
        let allowed = try await fixture.read { snapshot throws(StoreFailure) in
            try PinnedEventsReading.mayEditPins(as: PinsFixture.me, in: Self.room, snapshot: snapshot)
        }

        // Assert
        guard case .denied(.belowLevel) = below else {
            Issue.record("not denied below the level: \(below)")
            return
        }
        #expect(allowed == .allowed)
    }
}
