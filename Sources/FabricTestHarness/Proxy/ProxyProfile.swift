internal import FabricJSON

/// A whole-server behaviour the proxy applies to every JSON response (DC 6.10, DC 20.3).
///
/// Profiles run the integration suite against servers that differ from tuwunel in ways the spec allows, so
/// Fabric is shown to depend on the spec and not on what one server happens to do (C46).
package enum ProxyProfile: Sendable, Equatable {
    /// Every optional field the spec lets a server omit is omitted: no `unsigned.age` or `transaction_id`,
    /// empty arrays and zero counts absent, zero one-time-key counts absent (a non-zero count and the unused
    /// fallback key types are required), no `end` at the room start, and `use_state_after` dropped from `/sync`
    /// requests. Continuation tokens and the entries of maps (`failures`, the users of `device_keys`) stay. Needs
    /// the spec checkout.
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

    /// The event IDs of the malformed items `hostile` splices into every timeline (`MALFORMED_ITEMS` in
    /// `Tests/Peers/proxy/profiles.py`): Fabric keeps those whose identity reads inert in the room that first received
    /// them, so an oracle comparing stored order with the server's leaves them out under the sweep's `hostile` profile.
    package static let hostileSplicedEventIDs: Set<String> = ["$malformed-content", "$long-sender"]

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

/// Whose requests a proxy's profiles change (DC 6.10, the fault-matrix sweep of PLAN W13.1).
///
/// A sweep runs whole suites with Fabric seeing a lazy, hostile, skewed or minimal server while nio, the other
/// counterparts and the test's own oracle requests keep seeing tuwunel as it is, so a failure is Fabric's and never
/// a counterpart's reaction to a server the spec allows but the counterpart does not handle.
package enum ProfileClients: Sendable, Equatable {
    /// Every request through the proxy.
    case everyClient
    /// Only requests whose `User-Agent` starts with the prefix (Fabric's transport sends `Fabric/<version> ...`).
    case userAgentPrefix(String)
}
