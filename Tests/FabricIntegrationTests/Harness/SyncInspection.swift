import Foundation

import FabricJSON
import FabricTestHarness

/// One timeline event of a `/sync` response, reduced to what the profile tests compare.
struct ObservedEvent: Equatable {
    /// The event ID.
    let eventID: String
    /// The `unsigned.age`, when the response carries one.
    let age: Int64?
    /// The `origin_server_ts`.
    let originServerTimestamp: Int64
}

/// Reads the parts of a `/sync` response the tests assert on.
struct SyncInspection {
    /// The response.
    let response: RawJSONResponse

    /// The timeline events of a joined room, in order.
    func timelineEvents(of room: String) throws -> [JSONView] {
        let joined = try response.document().root.member("rooms").member("join")
        guard let entry = joined[JSONKey(room)] else {
            return []
        }
        return try entry.member("timeline").member("events").elements()
    }

    /// The events of a joined room's timeline whose `content.body` is `body`.
    func events(of room: String, withBody body: String) throws -> [ObservedEvent] {
        try timelineEvents(of: room).compactMap { event in
            guard (try? event.member("content").decode(String.self, at: "body")) == body else {
                return nil
            }
            return ObservedEvent(
                eventID: try event.decode(String.self, at: "event_id"),
                age: try event["unsigned"]?.decodeIfPresent(Int64.self, at: "age"),
                originServerTimestamp: try event.decode(Int64.self, at: "origin_server_ts"))
        }
    }

    /// The state keys of the `m.room.member` events in a joined room's `state` section.
    func memberStateKeys(of room: String) throws -> [String] {
        let joined = try response.document().root.member("rooms").member("join")
        guard let state = try joined[JSONKey(room)]?.member("state").member("events").elements() else {
            return []
        }
        return try state.compactMap { event in
            try event.decode(String.self, at: "type") == "m.room.member" ? try event.decode(String.self, at: "state_key") : nil
        }
    }

    /// The room IDs of one section (`join`, `invite`, `leave`) of the response.
    func roomIDs(in section: String) throws -> [String] {
        guard let rooms = try response.document().root.member("rooms")[JSONKey(section)] else {
            return []
        }
        return try rooms.members().map(\.key.rawValue)
    }
}
