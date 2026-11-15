internal import FabricJSON

/// A whole-server behaviour the proxy applies to every JSON response (DC 6.10, DC 20.3).
///
/// Profiles show Fabric servers that differ from tuwunel in ways the spec allows, so Fabric is shown to depend on the
/// spec and not on what one server happens to do (C46); a server-quirk test applies them as its `ServerFace` cases, and
/// a test of what Fabric offers on an older server applies `olderServer` itself (CR-W14-15).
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
    /// The server answers as an older one (CR-W14-15's older-version pass, owner decision 15): `GET /versions` lists only
    /// `versions` and no unstable feature, and `GET /capabilities` keeps only the capabilities named in `capabilities`,
    /// so every later version, feature and capability is missing as an older server leaves it out; every other answer
    /// passes unchanged. The defaults are v1.1 alone and the capabilities the spec defined by v1.1.
    case olderServer(versions: [String] = ProxyProfile.olderServerVersions, capabilities: [String] = ProxyProfile.olderServerCapabilities)
    /// Every answer's `Date` comes twice, the listener clock's before the server's, as from an intermediary that stamps
    /// its own (Python's `http.server` in front of a server does): one field value joining the two with a comma, which
    /// is how the client's transport hands repeated field lines over (RFC 9110 section 5.3).
    case repeatedDate
    /// No answer carries a `Date` field, as from a server or an intermediary that sends none: the server's is removed,
    /// the listener's own answers get none, and the one aiohttp would add is removed too.
    case noDate

    /// What `olderServer` advertises by default: v1.1 alone (`OLDER_SERVER_VERSIONS` in `Tests/Peers/proxy/profiles.py`).
    package static let olderServerVersions = ["v1.1"]
    /// The capabilities `olderServer` keeps by default: those the spec defined by v1.1 (`OLDER_SERVER_CAPABILITIES`).
    package static let olderServerCapabilities = ["m.change_password", "m.room_versions"]

    /// The event IDs of the malformed items `hostile` splices into every timeline (`MALFORMED_ITEMS` in
    /// `Tests/Peers/proxy/profiles.py`): Fabric keeps those whose identity reads inert in the room that first received
    /// them, so an oracle comparing stored order with the server's leaves them out under `ServerFace.hostile`.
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
        case .repeatedDate:
            ["name": "repeated-date"]
        case .noDate:
            ["name": "no-date"]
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
        case .olderServer(let versions, let capabilities):
            .object(
                JSONObject(
                    members: [
                        JSONObject.Member(key: "name", value: "older-server"),
                        JSONObject.Member(key: "versions", value: .array(versions.map(JSONValue.string))),
                        JSONObject.Member(key: "capabilities", value: .array(capabilities.map(JSONValue.string))),
                    ]))
        }
    }
}

/// Whose requests a proxy's profiles change (DC 6.10, ES 1.13.3).
///
/// A server-quirk case (`ServerFace`) shows Fabric a lazy, hostile, skewed or minimal server while nio, the other
/// counterparts and the test's own oracle requests keep seeing tuwunel as it is, so a failure is Fabric's and never
/// a counterpart's reaction to a server the spec allows but the counterpart does not handle.
package enum ProfileClients: Sendable, Equatable {
    /// Every request through the proxy.
    case everyClient
    /// Only requests whose `User-Agent` starts with the prefix (Fabric's transport sends `Fabric/<version> ...`).
    case userAgentPrefix(String)
}

/// Where a listener takes a time its answers carry from (`FaultProxy.setServerTime(age:date:)`, ES 1.13.3).
///
/// tuwunel stamps `unsigned.age` and the `Date` header from the real clock, so a test that held an answer for 90
/// virtual seconds would see an age of a few milliseconds and a `Date` that moved with the machine. From the virtual
/// clock both are exact: an event's age is the virtual time since it was sent (real time between advances counts as
/// zero), the `Date` the second the listener opened at plus the virtual seconds since. Profiles apply on top: `skewedAge`
/// shifts the virtual values, `specMinimum` omits the age.
package enum ServerTimeSource: Sendable, Equatable {
    /// As the server answered.
    case asServed
    /// From the listener's virtual clock; a listener on the real clock refuses it.
    case fromVirtualClock

    /// The wire value.
    var wire: String {
        switch self {
        case .asServed: "server"
        case .fromVirtualClock: "virtual_clock"
        }
    }
}
