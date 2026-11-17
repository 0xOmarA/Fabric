internal import FabricCore
internal import FabricJSON
internal import FabricRuntime

/// The `attention` control line: a full `AttentionFacts` value whose instants are offsets from the host's clock (PN
/// 4.4), published into the process's `AttentionSource`, which every commit context reads, and to the receipt gate.
///
/// ```
/// {"cmd": "attention", "args": {"window": "keyAndVisible", "session": "active", "lastInputMilliseconds": -1000,
///   "timeline": {"account": "…", "room": "!r", "thread": null, "liveEdge": "visible",
///                "rows": [{"event": "$e", "visibleSinceMilliseconds": -2000, "own": false}]}}}
/// {"cmd": "attention", "args": {"none": true}}
/// ```
///
/// Offsets are milliseconds relative to the moment the line is read, on the host's continuous clock (the clock attention
/// facts, receipts and commit contexts are on, so `advanceClock` ages them, CR-W6-4); a negative offset lies in the
/// past. A `lastInputMilliseconds` of `null` is no input since launch.
extension HostController {
    /// Publishes the facts of `arguments`; answers the publication's number (`{"publication": 4}`), which the receipt
    /// gate's `gate` event names once it has judged these facts.
    func attention(_ arguments: JSONView) async throws(ControlFailure) -> JSONValue {
        let facts = try AttentionReading.facts(arguments, now: environment.time.source.continuousNow)
        environment.attention.publish(facts)
        let publication = await surface.publish(facts)
        return ["publication": .number(JSONNumber(Int64(publication)))]
    }
}

/// The `receiptSwitch` control line: a conversation's Send Read Receipts switch as its details turn it (DESIGN.md 3.13.2).
///
/// ```
/// {"cmd": "receiptSwitch", "args": {"account": "…", "room": "!r", "send": false}}
/// ```
extension HostController {
    /// Turns the switch of `room` of `account` on (`send: true`), off (`false`) or back to never turned (`null`); the gate's
    /// later receipts in that room take their type from it through `ReceiptKindRule`.
    func receiptSwitch(_ arguments: JSONView) throws(ControlFailure) -> JSONValue {
        let account = try arguments.required(AccountKey.self, "account", of: "receiptSwitch")
        let room = try arguments.required(RoomId.self, "room", of: "receiptSwitch")
        let send = try arguments.optional(Bool.self, "send", of: "receiptSwitch")
        surface.receiptSwitches.set(send, of: room, account: account)
        return [:]
    }
}

/// Reads attention facts from a control line.
private enum AttentionReading {
    /// The facts of `arguments` with offsets from `now`.
    static func facts(_ arguments: JSONView, now: ContinuousClock.Instant) throws(ControlFailure) -> AttentionFacts {
        if try arguments.optional(Bool.self, "none", of: "attention") == true {
            return .none
        }
        let window: WindowAttention =
            switch try arguments.required(String.self, "window", of: "attention") {
            case "keyAndVisible": .keyAndVisible
            case "notAttended": .notAttended
            default: throw .badRequest("attention window is keyAndVisible or notAttended")
            }
        let session: SessionAttention =
            switch try arguments.required(String.self, "session", of: "attention") {
            case "active": .active
            case "inactive": .inactive
            default: throw .badRequest("attention session is active or inactive")
            }
        let input: InputHistory = try arguments.optional(Int64.self, "lastInputMilliseconds", of: "attention").map { .last(now + .milliseconds($0)) } ?? .none
        let timeline: TimelineView
        if let shown = arguments[JSONKey("timeline")], !shown.isNull {
            timeline = .showing(try visible(shown, now: now))
        } else {
            timeline = .none
        }
        return .app(AppAttention(window: window, session: session, lastInput: input, timeline: timeline))
    }

    /// The visible timeline of `shown`.
    private static func visible(_ shown: JSONView, now: ContinuousClock.Instant) throws(ControlFailure) -> VisibleTimeline {
        let room = try shown.required(RoomId.self, "room", of: "attention timeline")
        let thread: ThreadSelection = try shown.optional(EventId.self, "thread", of: "attention timeline").map { .thread(root: $0) } ?? .main
        let liveEdge: LiveEdgeVisibility =
            switch try shown.required(String.self, "liveEdge", of: "attention timeline") {
            case "visible": .visible
            case "scrolledAway": .scrolledAway
            default: throw .badRequest("attention liveEdge is visible or scrolledAway")
            }
        let elements: [JSONView]
        do {
            elements = try shown[JSONKey("rows")]?.elements() ?? []
        } catch {
            throw .badRequest("attention rows is an array")
        }
        let rows = try elements.map { row throws(ControlFailure) in
            VisibleRowFact(
                event: EventKey(room: room, event: try row.required(EventId.self, "event", of: "attention row")),
                visibleSince: now + .milliseconds(try row.required(Int64.self, "visibleSinceMilliseconds", of: "attention row")),
                authorship: try row.optional(Bool.self, "own", of: "attention row") == true ? .ownEvent : .otherUser)
        }
        return VisibleTimeline(
            account: try shown.required(AccountKey.self, "account", of: "attention timeline"), room: room, thread: thread, liveEdge: liveEdge,
            rows: rows)
    }
}
