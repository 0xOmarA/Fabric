internal import FabricJSON

/// A whole-server behaviour the proxy applies to every JSON response (DC 6.10, DC 20.3).
///
/// Profiles run the integration suite against servers that differ from tuwunel in ways the spec allows, so
/// Fabric is shown to depend on the spec and not on what one server happens to do (C46).
package enum ProxyProfile: Sendable, Equatable {
    /// Every optional field the spec lets a server omit is omitted: no `unsigned.age` or `transaction_id`,
    /// empty arrays and zero counts absent, no one-time-key counts, no `end` at the room start, and
    /// `use_state_after` dropped from `/sync` requests. Continuation tokens stay. Needs the spec checkout.
    case specMinimum
    /// Member events of users who sent none of the response's timeline events are removed, in every room,
    /// encrypted ones included.
    case lazyEverywhere
    /// Duplicated events, rooms listed in two sections, timestamps ten years ahead and malformed items spliced
    /// into timelines.
    case hostile
    /// `unsigned.age` shifted by `age`, `origin_server_ts` by `timestamp` and, when given, the `Date` header
    /// by `date`, the way clock skew between federated servers shows up (BB F21).
    case skewedAge(age: Duration, timestamp: Duration, date: Duration?)

    /// The wire form.
    var json: JSONValue {
        switch self {
        case .specMinimum:
            ["name": "spec-minimum"]
        case .lazyEverywhere:
            ["name": "lazy-everywhere"]
        case .hostile:
            ["name": "hostile"]
        case .skewedAge(let age, let timestamp, let date):
            .object(
                JSONObject(
                    members: [
                        JSONObject.Member(key: "name", value: "skewed-age"),
                        JSONObject.Member(key: "age_shift_ms", value: .number(JSONNumber(age.wholeMilliseconds))),
                        JSONObject.Member(key: "timestamp_shift_ms", value: .number(JSONNumber(timestamp.wholeMilliseconds))),
                    ]
                        + (date.map {
                            [JSONObject.Member(key: "date_shift_seconds", value: .number(JSONNumber($0.wholeMilliseconds / 1000)))]
                        } ?? [])))
        }
    }
}
