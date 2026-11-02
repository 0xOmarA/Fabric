import FabricCore
import Foundation

/// Large synthetic `/sync` bodies, written as JSON text so tens of thousands of events build in milliseconds. The
/// members are synthetic, a weaker oracle for server behaviour, exact for Fabric's bounds (BB-A22).
enum SyntheticSync {
    /// A response with `rooms` (each a `"<room id>": {...}` member of `rooms.join`), `toDevice`, account data and
    /// `presence` events; the `presence` section is left out when there are none, so other bodies stay as they were.
    static func response(
        nextBatch: String, joined rooms: [String] = [], toDevice: [String] = [], accountData: [String] = [], presence: [String] = []
    ) -> [UInt8] {
        let join = rooms.joined(separator: ",")
        let presenceSection = presence.isEmpty ? "" : #""presence":{"events":[\#(presence.joined(separator: ","))]},"#
        return Array(
            #"{"next_batch":"\#(nextBatch)","to_device":{"events":[\#(toDevice.joined(separator: ","))]},"account_data":{"events":[\#(accountData.joined(separator: ","))]},\#(presenceSection)"rooms":{"join":{\#(join)}}}"#
                .utf8)
    }

    /// An `m.presence` event of `sender` with `content` (a JSON object).
    static func presence(sender: String, content: String) -> String {
        #"{"type":"m.presence","sender":"\#(sender)","content":\#(content)}"#
    }

    /// One joined room member of `rooms.join`; the `summary` section, with `joinedCount` as its `m.joined_member_count`,
    /// is left out when there is no count, so other bodies stay as they were.
    static func room(_ id: String, state: [String], timeline: [String], limited: Bool = false, joinedCount: Int? = nil) -> String {
        let summary = joinedCount.map { #""summary":{"m.joined_member_count":\#($0)},"# } ?? ""
        return #""\#(id)":{\#(summary)"state_after":{"events":[\#(state.joined(separator: ","))]},"timeline":{"events":[\#(timeline.joined(separator: ","))],"limited":\#(limited),"prev_batch":"p_\#(id)"}}"#
    }

    /// A state event.
    static func state(_ id: String, type: String, key: String, sender: String, content: String) -> String {
        #"{"event_id":"\#(id)","type":"\#(type)","state_key":"\#(key)","sender":"\#(sender)","origin_server_ts":1000,"content":\#(content)}"#
    }

    /// A message event.
    static func message(_ id: String, sender: String, body: String, ts: Int = 2_000) -> String {
        #"{"event_id":"\#(id)","type":"m.room.message","sender":"\#(sender)","origin_server_ts":\#(ts),"content":{"msgtype":"m.text","body":"\#(body)"}}"#
    }

    /// The state of a new room created by `creator`: create, power levels, join rules, history visibility and,
    /// when asked, encryption.
    static func baseState(room: String, creator: String, encrypted: Bool) -> [String] {
        let tag = room.replacingOccurrences(of: "!", with: "").replacingOccurrences(of: ":", with: "_")
        var events = [
            state("$create_\(tag)", type: "m.room.create", key: "", sender: creator, content: #"{"room_version":"11","creator":"\#(creator)"}"#),
            state("$power_\(tag)", type: "m.room.power_levels", key: "", sender: creator, content: #"{"users":{"\#(creator)":100}}"#),
            state("$rules_\(tag)", type: "m.room.join_rules", key: "", sender: creator, content: #"{"join_rule":"public"}"#),
            state("$visibility_\(tag)", type: "m.room.history_visibility", key: "", sender: creator, content: #"{"history_visibility":"shared"}"#),
        ]
        if encrypted {
            events.append(state("$encryption_\(tag)", type: "m.room.encryption", key: "", sender: creator, content: #"{"algorithm":"m.megolm.v1.aes-sha2"}"#))
        }
        return events
    }

    /// The member events of `count` synthetic users of `room`, `@m<n>_<tag>:example.org`.
    static func members(of room: String, count: Int) -> [String] {
        let tag = room.replacingOccurrences(of: "!", with: "").replacingOccurrences(of: ":", with: "_")
        return (0..<count).map { index in
            let user = "@m\(index)_\(tag):example.org"
            return state("$member_\(index)_\(tag)", type: "m.room.member", key: user, sender: user, content: #"{"membership":"join","displayname":"Member \#(index)"}"#)
        }
    }

    /// The account's own join of `room`.
    static func ownJoin(of room: String, user: String) -> String {
        let tag = room.replacingOccurrences(of: "!", with: "").replacingOccurrences(of: ":", with: "_")
        return state("$own_\(tag)", type: "m.room.member", key: user, sender: user, content: #"{"membership":"join"}"#)
    }
}
