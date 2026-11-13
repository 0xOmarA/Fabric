import FabricAPI
import FabricCore
package import FabricJSON

/// A rewrite of the answers to some requests, as a homeserver with that quirk would give them (`MemoryHomeserver.shape`):
/// scripted `unsigned.age`, optional fields left out, lazy-loaded members, no `Date` header or a shifted one. A test that depends on a
/// server quirk runs its quirk cases on the memory homeserver with these instead of a proxy profile in front of
/// tuwunel (docs/TESTING.md 2, "Servers"). Shaping applies to JSON bodies only and runs when the answer is delivered,
/// so an age read from the server clock is the age at that instant.
package enum ResponseShaping: Sendable, Equatable {
    /// Every event in the body gets `unsigned.age` as the script says.
    case unsignedAge(AgeScript)
    /// Every member the path reaches is removed: an optional field a minimal server leaves out.
    case removing(JSONPath)
    /// Every member the path reaches is set to the value, added to each object the path's last key is looked up in
    /// that lacks it: a field a server fills with its own figures (`unread_notifications`), which a client must not
    /// trust over its own.
    case setting(JSONPath, JSONValue)
    /// The `state` of each joined room in a `/sync` body keeps only the `m.room.member` events of senders in that room's
    /// timeline, as a server applying `lazy_load_members` sends it whatever the filter asked.
    case lazyMembers
    /// No `Date` header: the client learns nothing of the server's clock.
    case withoutDate
    /// The `Date` header reads the server clock moved by the duration, as a homeserver whose wall clock was stepped (or
    /// runs skewed) while the clients' clocks stay put: the client learns of a homeserver time that moved ahead without
    /// any time passing for it, so only a deadline on the homeserver's clock can follow it. The server's own clock, its
    /// long polls and the body's stamps and ages stay unshifted. Shifts of several matching rules add up; `withoutDate`
    /// wins over any shift.
    case shiftingDate(Duration)
    /// The `Date` header as a proxy in front of the server leaves it (`DateMangling`), after any shift; `withoutDate`
    /// wins over it.
    case manglingDate(DateMangling)
}

/// How a proxy in front of a homeserver leaves its `Date` header.
package enum DateMangling: Sendable, Equatable {
    /// The proxy's own `Date`, this far from the server's, in front of the server's, as one field joined by ", " the way
    /// Foundation hands a client a repeated field (`Fri, 13 Nov 2026 03:37:56 GMT, Fri, 13 Nov 2026 03:37:56 GMT`).
    case doubled(proxyOffset: Duration)
    /// The text in place of the date.
    case replaced(String)
}

/// How shaping sets `unsigned.age`.
package enum AgeScript: Sendable, Equatable {
    /// The same age on every event.
    case fixed(Duration)
    /// The listed events get these ages; every other event keeps what it has.
    case perEvent([String: Duration])
    /// The server clock at delivery minus the event's `origin_server_ts`, as a real server computes it; negative for an
    /// event stamped after the server's now (a skewed sender).
    case fromServerClock
    /// No `unsigned.age` on any event.
    case removed
}

/// A path into a JSON body: object keys, and `each` for every member of an object or element of an array.
package struct JSONPath: Sendable, Hashable {
    /// The steps from the root; the last one names what is removed.
    package let steps: [JSONPathStep]

    /// A path of `steps`.
    package init(_ steps: JSONPathStep...) {
        self.steps = steps
    }
}

/// One step of a `JSONPath`.
package enum JSONPathStep: Sendable, Hashable {
    /// The member with this key.
    case key(String)
    /// Every member of an object, every element of an array.
    case each
}

/// The rewrites behind `ResponseShaping`.
enum Shaper {
    /// `value` with `shaping` applied at server time `now`.
    static func apply(_ shaping: ResponseShaping, to value: JSONValue, now: ServerInstant) -> JSONValue {
        switch shaping {
        case .unsignedAge(let script): events(in: value) { setAge(of: $0, script, now: now) }
        case .removing(let path): removing(path.steps[...], from: value)
        case .setting(let path, let new): setting(path.steps[...], to: new, in: value)
        case .lazyMembers: lazyMembers(in: value)
        case .withoutDate, .shiftingDate, .manglingDate: value
        }
    }

    /// `value` with every event object in it, at any depth, replaced by `rewrite` of it. An event is an object with a
    /// string `event_id` and a number `origin_server_ts`.
    private static func events(in value: JSONValue, _ rewrite: (JSONObject) -> JSONObject) -> JSONValue {
        switch value {
        case .array(let elements):
            return .array(elements.map { events(in: $0, rewrite) })
        case .object(let object):
            let members = object.members.map { JSONObject.Member(key: $0.key, value: events(in: $0.value, rewrite)) }
            let inner = JSONObject(members: members)
            return .object(isEvent(inner) ? rewrite(inner) : inner)
        case .null, .bool, .number, .string:
            return value
        }
    }

    /// Whether `object` is an event.
    private static func isEvent(_ object: JSONObject) -> Bool {
        guard case .string = object["event_id"], case .number = object["origin_server_ts"] else {
            return false
        }
        return true
    }

    /// `event` with `unsigned.age` set as `script` says.
    private static func setAge(of event: JSONObject, _ script: AgeScript, now: ServerInstant) -> JSONObject {
        let age: AgeEdit
        switch script {
        case .fixed(let duration):
            age = .set(duration.wholeMilliseconds)
        case .perEvent(let ages):
            guard case .string(let id) = event["event_id"], let duration = ages[id] else {
                return event
            }
            age = .set(duration.wholeMilliseconds)
        case .fromServerClock:
            guard case .number(let number) = event["origin_server_ts"], let stamp = try? number.int64() else {
                return event
            }
            age = .set(now.milliseconds.subtractingSaturating(stamp))
        case .removed:
            age = .remove
        }
        var edited = event
        var unsigned: JSONObject
        if case .object(let existing) = event["unsigned"] {
            unsigned = existing
        } else {
            unsigned = JSONObject()
        }
        switch age {
        case .set(let milliseconds): unsigned["age"] = .number(JSONNumber(milliseconds))
        case .remove: unsigned["age"] = Optional.none
        }
        // An event that had no `unsigned` gets none for a removed age; `Optional.none` because `JSONValue` is a nil
        // literal itself.
        if unsigned.members.isEmpty && event["unsigned"] == nil {
            edited["unsigned"] = Optional.none
        } else {
            edited["unsigned"] = .object(unsigned)
        }
        return edited
    }

    /// `value` without the members `steps` reach.
    private static func removing(_ steps: ArraySlice<JSONPathStep>, from value: JSONValue) -> JSONValue {
        guard let step = steps.first else {
            return value
        }
        let rest = steps.dropFirst()
        switch (step, value) {
        case (.key(let key), .object(var object)):
            guard let member = object[JSONKey(key)] else {
                return value
            }
            // `JSONValue` is a nil literal itself, so a removal assigns `Optional.none`, never `nil` through a ternary.
            if rest.isEmpty {
                object[JSONKey(key)] = Optional.none
            } else {
                object[JSONKey(key)] = removing(rest, from: member)
            }
            return .object(object)
        case (.each, .object(let object)):
            guard !rest.isEmpty else {
                return .object(JSONObject())
            }
            return .object(
                JSONObject(members: object.members.map { .init(key: $0.key, value: removing(rest, from: $0.value)) }))
        case (.each, .array(let elements)):
            guard !rest.isEmpty else {
                return .array([])
            }
            return .array(elements.map { removing(rest, from: $0) })
        case (.key, _), (.each, _):
            return value
        }
    }

    /// `value` with the members `steps` reach set to `new`: the last step's key is added to each object it is looked up
    /// in, while every earlier step only follows what is there. A last step of `each` sets every member or element.
    private static func setting(_ steps: ArraySlice<JSONPathStep>, to new: JSONValue, in value: JSONValue) -> JSONValue {
        guard let step = steps.first else {
            return new
        }
        let rest = steps.dropFirst()
        switch (step, value) {
        case (.key(let key), .object(var object)):
            if let member = object[JSONKey(key)] {
                object[JSONKey(key)] = setting(rest, to: new, in: member)
            } else if rest.isEmpty {
                object[JSONKey(key)] = new
            }
            return .object(object)
        case (.each, .object(let object)):
            return .object(JSONObject(members: object.members.map { .init(key: $0.key, value: setting(rest, to: new, in: $0.value)) }))
        case (.each, .array(let elements)):
            return .array(elements.map { setting(rest, to: new, in: $0) })
        case (.key, _), (.each, _):
            return value
        }
    }

    /// A `/sync` body whose joined rooms keep in `state` only the member events of their timeline's senders.
    private static func lazyMembers(in value: JSONValue) -> JSONValue {
        guard case .object(var body) = value, case .object(var rooms) = body["rooms"],
            case .object(let joined) = rooms["join"]
        else {
            return value
        }
        let trimmed = joined.members.map { member -> JSONObject.Member in
            guard case .object(let room) = member.value else {
                return member
            }
            return JSONObject.Member(key: member.key, value: .object(lazyMembers(ofRoom: room)))
        }
        rooms["join"] = .object(JSONObject(members: trimmed))
        body["rooms"] = .object(rooms)
        return .object(body)
    }

    /// One joined room with its `state` events trimmed to the timeline senders' memberships.
    private static func lazyMembers(ofRoom room: JSONObject) -> JSONObject {
        let senders = Set(eventObjects(room["timeline"]).compactMap { event -> String? in
            guard case .string(let sender) = event["sender"] else {
                return nil
            }
            return sender
        })
        guard case .object(var state) = room["state"], case .array(let events) = state["events"] else {
            return room
        }
        let kept = events.filter { event in
            guard case .object(let object) = event, case .string("m.room.member") = object["type"] else {
                return true
            }
            guard case .string(let member) = object["state_key"] else {
                return true
            }
            return senders.contains(member)
        }
        var trimmed = room
        state["events"] = .array(kept)
        trimmed["state"] = .object(state)
        return trimmed
    }

    /// The event objects of a `{"events": [...]}` section.
    private static func eventObjects(_ section: JSONValue?) -> [JSONObject] {
        guard case .object(let object) = section, case .array(let events) = object["events"] else {
            return []
        }
        return events.compactMap { event in
            guard case .object(let object) = event else {
                return nil
            }
            return object
        }
    }
}

/// What a shaping does to one event's `unsigned.age`.
private enum AgeEdit {
    /// Sets it to this many milliseconds.
    case set(Int64)
    /// Removes it.
    case remove
}

/// Saturating subtraction for ages, which an event stamped far from the server's now must not trap on.
extension Int64 {
    /// `self - other`, saturating at the ends of the range instead of trapping.
    fileprivate func subtractingSaturating(_ other: Int64) -> Int64 {
        let (difference, overflow) = subtractingReportingOverflow(other)
        guard overflow else {
            return difference
        }
        return other < 0 ? .max : .min
    }
}
