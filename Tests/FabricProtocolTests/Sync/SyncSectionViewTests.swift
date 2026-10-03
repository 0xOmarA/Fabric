import Testing

import FabricCore
import FabricJSON
import FabricProtocol

/// The typed views of a `/sync` response read through `JSONStreamReader` (backbone 2.1; spec `sync.yaml`).
struct SyncSectionViewTests {
    /// Head sections come before rooms whatever the byte order, and each decodes into its typed view; unknown
    /// sections and membership groups are kept verbatim.
    @Test func headSectionsPrecedeRoomsAndDecodeTyped() throws {
        // Arrange
        let reader = try JSONStreamReader(body: .memory(Array(SyncFixture.body.utf8)), layout: SyncFixture.layout)

        // Act
        var items = reader.items()
        var views: [SyncSectionView] = []
        while let item = try items.next() {
            views.append(SyncSectionView(item))
        }

        // Assert
        #expect(views.map(\.label) == ["unknown:org.example.section", "nextBatch", "accountData", "toDevice", "deviceLists", "oneTimeKeyCounts", "room", "room", "unknown:rooms.org.example.!u:fabric.test"])
        #expect(views[1] == .nextBatch(try SyncToken("s2")))
        guard case .deviceLists(let lists) = views[4], case .oneTimeKeyCounts(let counts) = views[5] else {
            Issue.record("expected device lists and key counts")
            return
        }
        #expect(lists.changed.map(\.validValue) == [try UserId("@b:fabric.test"), nil])
        #expect(lists.left.isEmpty)
        #expect(counts.counts == ["signed_curve25519": 5])
    }

    /// A joined room decodes its timeline per item, its flags and hints, and marks its oversized state array
    /// as partitioned.
    @Test func joinedRoomDecodesTimelineHintsAndPartitionedState() throws {
        // Arrange
        let reader = try JSONStreamReader(body: .memory(Array(SyncFixture.body.utf8)), layout: SyncFixture.layout)
        let member = try #require(reader.members.first)

        // Act
        let view = SyncSectionView(.member(member, try reader.view(of: member)))

        // Assert
        guard case .room(let room) = view, case .joined(let joined) = room.body else {
            Issue.record("expected a joined room, got \(view)")
            return
        }
        #expect(room.room == (try RoomId("!r:fabric.test")))
        #expect(room.membership == .join)
        #expect(joined.timeline.events.map { $0.validValue?.eventId } == [try EventId("$m1"), nil])
        #expect(joined.timeline.limited == .limited)
        #expect(joined.timeline.prevBatch == .present(try PaginationToken("p1")))
        #expect(joined.summary.heroes == .present([try UserId("@b:fabric.test")]))
        #expect(joined.summary.joinedMemberCount == .present(2))
        #expect(joined.summary.invitedMemberCount == .absent)
        #expect(joined.unread.highlightCount == .present(1))
        #expect(joined.ephemeral.count == 1)
        guard case .partitioned(let array) = joined.state.stateAfter else {
            Issue.record("expected a partitioned state_after")
            return
        }
        #expect(array.count == 3)
        #expect(joined.state.legacyState == nil)
    }

    /// A partitioned state array arrives as parts within the budget, each event decoded with its room's
    /// container rule; an event without `state_key` in a state array is malformed.
    @Test func partitionedStateArrivesInDecodedParts() throws {
        // Arrange
        let reader = try JSONStreamReader(body: .memory(Array(SyncFixture.body.utf8)), layout: SyncFixture.layout)
        let member = try #require(reader.members.first)
        let array = try #require(member.partitions.first)

        // Act
        var parts = try reader.parts(of: array)
        var views: [RoomStatePartView] = []
        while let part = try parts.next() {
            views.append(try RoomStatePartView(member: member, array: array, part: part))
        }

        // Assert
        #expect(views.map(\.index) == [0, 1])
        #expect(views.allSatisfy { $0.array == .stateAfter && $0.membership == .join })
        guard case .roomState(let first) = views[0].events, case .roomState(let second) = views[1].events else {
            Issue.record("expected room state parts")
            return
        }
        #expect(first.map { $0.validValue?.category } == [.state(StateKey("")), .state(StateKey("@b:fabric.test"))])
        guard case .malformed(_, let error) = second[0] else {
            Issue.record("expected the message in the state array to be malformed")
            return
        }
        #expect(error.failure == .constraint(JSONConstraintViolation(rule: "sync.stateEventWithoutStateKey")))
    }

    /// An invited room carries its stripped state; a room whose timeline is not an object is malformed whole.
    @Test func invitedRoomCarriesStrippedStateAndBrokenRoomIsMalformed() throws {
        // Arrange
        let body = #"{"rooms":{"invite":{"!i:fabric.test":{"invite_state":{"events":[{"type":"m.room.name","state_key":"","sender":"@b:fabric.test","content":{"name":"x"}}]}}},"join":{"!bad:fabric.test":{"timeline":7}}}}"#
        let reader = try JSONStreamReader(body: .memory(Array(body.utf8)), layout: .syncResponse)

        // Act
        let views = try reader.members.map { SyncSectionView(.member($0, try reader.view(of: $0))) }

        // Assert
        guard case .room(let invited) = views[0], case .invited(.inline(let stripped)) = invited.body else {
            Issue.record("expected an invited room, got \(views[0])")
            return
        }
        #expect(stripped.map { $0.validValue?.type } == [try EventType("m.room.name")])
        guard case .malformed(let path, _, let error) = views[1] else {
            Issue.record("expected a malformed room, got \(views[1])")
            return
        }
        #expect(path == ["rooms", "join", "!bad:fabric.test"])
        #expect(error.path == [.key("timeline")])
    }
}

/// The response the sync tests read.
enum SyncFixture {
    /// A layout whose parts hold at most two events, so the fixture's three-event `state_after` is partitioned.
    static var layout: JSONStreamLayout {
        get throws {
            JSONStreamLayout(
                fanOutKey: "rooms", partitionPaths: JSONStreamLayout.syncResponse.partitionPaths,
                partBudget: try PartBudget(maxElements: 2, maxBytes: 1 << 20))
        }
    }

    /// A response with rooms before the head sections, as tuwunel writes it (DC D21).
    static let body = #"""
        {"org.example.section":{"x":1},
        "rooms":{"join":{"!r:fabric.test":{
          "timeline":{"events":[{"event_id":"$m1","type":"m.room.message","sender":"@a:fabric.test","origin_server_ts":1,"content":{"body":"hi"}},{"event_id":7}],"limited":true,"prev_batch":"p1"},
          "state_after":{"events":[
            {"event_id":"$s1","type":"m.room.name","state_key":"","sender":"@a:fabric.test","origin_server_ts":1,"content":{"name":"n"}},
            {"event_id":"$s2","type":"m.room.member","state_key":"@b:fabric.test","sender":"@b:fabric.test","origin_server_ts":2,"content":{"membership":"join"}},
            {"event_id":"$s3","type":"m.room.message","sender":"@b:fabric.test","origin_server_ts":3,"content":{}}]},
          "summary":{"m.heroes":["@b:fabric.test"],"m.joined_member_count":2},
          "unread_notifications":{"highlight_count":1},
          "ephemeral":{"events":[{"type":"m.receipt","content":{"$m1":{"m.read":{"@b:fabric.test":{"ts":5}}}}}]}}},
         "invite":{"!i:fabric.test":{"invite_state":{"events":[]}}},
         "org.example":{"!u:fabric.test":{}}},
        "next_batch":"s2",
        "account_data":{"events":[{"type":"m.direct","content":{}}]},
        "to_device":{"events":[{"sender":"@b:fabric.test","type":"m.dummy","content":{}}]},
        "device_lists":{"changed":["@b:fabric.test","bad"]},
        "device_one_time_keys_count":{"signed_curve25519":5}}
        """#
}

/// A short name of each view for order assertions.
extension SyncSectionView {
    /// The case name, with the path of unknown items.
    var label: String {
        switch self {
        case .nextBatch: "nextBatch"
        case .accountData: "accountData"
        case .presence: "presence"
        case .toDevice: "toDevice"
        case .deviceLists: "deviceLists"
        case .oneTimeKeyCounts: "oneTimeKeyCounts"
        case .unusedFallbackKeyTypes: "unusedFallbackKeyTypes"
        case .room: "room"
        case .unknown(let path, _): "unknown:" + path.map(\.rawValue).joined(separator: ".")
        case .malformed(let path, _, _): "malformed:" + path.map(\.rawValue).joined(separator: ".")
        }
    }
}
