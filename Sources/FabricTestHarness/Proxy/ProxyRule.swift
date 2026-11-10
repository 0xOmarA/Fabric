package import FabricJSON
package import Foundation

/// Which requests a proxy rule applies to; every present field must hold.
package struct ProxyMatch: Sendable, Equatable {
    /// The HTTP method.
    package var method: HTTPMethod?
    /// A regular expression searched in the request path; anchor it with `^` and `$`.
    package var path: String?
    /// Whether the request carries `since`, which separates a `/sync` continuation from an initial sync.
    package var since: SinceMatch?
    /// The access token of the request.
    package var token: String?
    /// Query parameters the request must carry.
    package var query: [String: String]

    /// A match; omitted fields match everything.
    package init(
        method: HTTPMethod? = nil, path: String? = nil, since: SinceMatch? = nil, token: String? = nil,
        query: [String: String] = [:]
    ) {
        self.method = method
        self.path = path
        self.since = since
        self.token = token
        self.query = query
    }

    /// Every request.
    package static let any = ProxyMatch()

    /// Requests whose path matches the exact `path`.
    package static func exactPath(_ path: String, method: HTTPMethod? = nil) -> ProxyMatch {
        ProxyMatch(method: method, path: "^" + NSRegularExpression.escapedPattern(for: path) + "$")
    }

    /// The wire form.
    var json: JSONValue {
        .object(
            JSONObject(
                members: [
                    method.map { JSONObject.Member(key: "method", value: .string($0.rawValue)) },
                    path.map { JSONObject.Member(key: "path", value: .string($0)) },
                    since.map { JSONObject.Member(key: "since", value: .string($0.rawValue)) },
                    token.map { JSONObject.Member(key: "token", value: .string($0)) },
                    query.isEmpty
                        ? nil
                        : JSONObject.Member(
                            key: "query",
                            value: .object(
                                JSONObject(
                                    members: query.sorted { $0.key < $1.key }.map {
                                        JSONObject.Member(key: JSONKey($0.key), value: .string($0.value))
                                    }))),
                ].compactMap { $0 }))
    }
}

/// Whether a request carries `since`.
package enum SinceMatch: String, Sendable, Equatable {
    /// A continuation: the request a sync loop makes after its first.
    case present
    /// An initial sync.
    case absent
}

/// What a rule does to the requests it matches (DC 20.3, ES 1.13.3).
package enum ProxyFault: Sendable, Equatable {
    /// Waits before the request is forwarded, before the first byte of the answer, or between headers and body.
    case delay(Duration, at: DelayPoint)
    /// Accepts the request and never answers, never resets: the stale connection after sleep.
    case blackHole
    /// Forwards the request, then closes the connection without an answer: the outcome is unknown.
    case dropAfterForward
    /// Answers with a made-up status and body.
    case replace(ReplacementResponse, forward: ForwardPolicy)
    /// Sends the body at this many bytes per second.
    case throttle(bytesPerSecond: Int)
    /// Answers with the previous response body of the same path again.
    case duplicate
    /// Holds the answer until the condition is met.
    case hold(name: String, until: HoldCondition)
    /// Rewrites the JSON body of the answer.
    case rewrite([JSONRewrite])
    /// Cuts the body after this many bytes and closes the connection.
    case truncate(atByte: Int)
    /// Sends this many bytes of the body (of the ranged body when `serveRanges` applies too), then closes the
    /// connection, so the client is left holding a partial download (ES 1.13.3).
    case dropAfterBytes(Int)
    /// Answers `Range` requests from the upstream body, which tuwunel cannot (ES E11, 4.2): 206 with
    /// `Content-Range`, 416 past the end, the whole body with 200 when `If-Range` no longer matches; every
    /// answer carries `Accept-Ranges: bytes` and the validators of `ranges`.
    case serveRanges(RangeServing)
    /// Keeps the answer's status and body for `FaultProxy.recordedResponses()`: what the server handed the client,
    /// such as the new tokens of a refresh, which the secrets audit must look for in the logs (BB-A17).
    case record
    /// Sends the request (method, query, headers and body) to this absolute URL instead of the upstream, the way a
    /// reverse proxy routes one path elsewhere; the answer comes back unchanged, redirects included. The legacy SSO
    /// variant relays its fixed callback path to the broker's per-provider callback with it (ES 1.13.1).
    case forward(to: URL)
    /// A token bucket on the listener's clock holding `burst` requests and gaining one every `interval`: a matching
    /// request it has no room for is answered 429 `M_LIMIT_EXCEEDED` with `retry_after_ms` and `Retry-After` (the time
    /// until it has room, whole seconds rounded up) without reaching the server, and takes nothing from the bucket. The
    /// bucket starts full. A server's own rate limiter refills on real time; this one moves only when the test advances
    /// a virtual clock, so a client's back-off and retry are exact (ES 1.13.3).
    case rateLimit(interval: Duration, burst: Int)

    /// The wire form.
    var json: JSONValue {
        switch self {
        case .delay(let duration, let point):
            ["kind": "delay", "milliseconds": .number(JSONNumber(duration.wholeMilliseconds)), "at": .string(point.rawValue)]
        case .blackHole:
            ["kind": "black_hole"]
        case .dropAfterForward:
            ["kind": "drop_after_forward"]
        case .replace(let response, let forward):
            .object(
                JSONObject(
                    members: [
                        JSONObject.Member(key: "kind", value: "replace"),
                        JSONObject.Member(key: "forward", value: .string(forward.rawValue)),
                    ] + response.members))
        case .throttle(let bytesPerSecond):
            ["kind": "throttle", "bytes_per_second": .number(JSONNumber(bytesPerSecond))]
        case .duplicate:
            ["kind": "duplicate"]
        case .hold(let name, let condition):
            ["kind": "hold", "name": .string(name), "until": condition.json]
        case .rewrite(let rules):
            ["kind": "rewrite", "rules": .array(rules.map(\.json))]
        case .truncate(let byte):
            ["kind": "truncate", "at_byte": .number(JSONNumber(byte))]
        case .dropAfterBytes(let count):
            ["kind": "drop_after_bytes", "bytes": .number(JSONNumber(count))]
        case .serveRanges(let serving):
            .object(JSONObject(members: [JSONObject.Member(key: "kind", value: "serve_ranges")] + serving.members))
        case .record:
            ["kind": "record"]
        case .forward(let url):
            ["kind": "forward", "url": .string(url.absoluteString)]
        case .rateLimit(let interval, let burst):
            [
                "kind": "rate_limit", "interval_milliseconds": .number(JSONNumber(interval.wholeMilliseconds)),
                "burst": .number(JSONNumber(burst)),
            ]
        }
    }
}

/// How the `serveRanges` fault answers: which validators it sends and how it may lie.
package struct RangeServing: Sendable, Equatable {
    /// The validators every answer carries.
    package var validators: RangeValidators
    /// The entity tag to send instead of the one derived from the body; a later rule with another tag stands
    /// for a representation that changed between two requests.
    package var entityTag: String?
    /// A first byte a 206 claims in `Content-Range` while it serves the requested bytes, so a client that does
    /// not check the header would splice the wrong bytes.
    package var misreportedStart: Int?

    /// Range serving with a body-derived entity tag and honest `Content-Range` headers unless stated.
    package init(validators: RangeValidators = .entityTag, entityTag: String? = nil, misreportedStart: Int? = nil) {
        self.validators = validators
        self.entityTag = entityTag
        self.misreportedStart = misreportedStart
    }

    /// The wire fields.
    fileprivate var members: [JSONObject.Member] {
        [
            JSONObject.Member(key: "validator", value: .string(validators.rawValue)),
            entityTag.map { JSONObject.Member(key: "etag", value: .string($0)) },
            misreportedStart.map { JSONObject.Member(key: "misreport_start", value: .number(JSONNumber($0))) },
        ].compactMap { $0 }
    }
}

/// The validators a range-serving answer carries.
package enum RangeValidators: String, Sendable, Equatable {
    /// A strong `ETag`.
    case entityTag = "etag"
    /// `Last-Modified` only.
    case lastModified = "last_modified"
    /// Both.
    case both
    /// Neither, so a client has nothing to make a resumed request conditional on.
    case none
}

/// Where in the exchange a delay applies.
package enum DelayPoint: String, Sendable, Equatable {
    /// Before the request is forwarded to the server.
    case request
    /// After the server answered, before the first byte reaches the client.
    case firstByte = "first_byte"
    /// After the headers, before the body.
    case body
}

/// Whether a replaced response still lets the request reach the server.
package enum ForwardPolicy: String, Sendable, Equatable {
    /// The server never sees the request.
    case never
    /// The request is forwarded and its real answer discarded.
    case after
}

/// A made-up response.
package struct ReplacementResponse: Sendable, Equatable {
    /// The HTTP status.
    package var status: Int
    /// The body.
    package var body: ReplacementBody
    /// The `Content-Type`.
    package var contentType: String
    /// Extra headers, such as `Retry-After`.
    package var headers: [String: String]

    /// A response; the content type defaults to JSON.
    package init(status: Int, body: ReplacementBody, contentType: String = "application/json", headers: [String: String] = [:]) {
        self.status = status
        self.body = body
        self.contentType = contentType
        self.headers = headers
    }

    /// The wire fields.
    fileprivate var members: [JSONObject.Member] {
        [
            JSONObject.Member(key: "status", value: .number(JSONNumber(status))),
            JSONObject.Member(key: "body", value: body.json),
            JSONObject.Member(key: "content_type", value: .string(contentType)),
            JSONObject.Member(
                key: "headers",
                value: .object(
                    JSONObject(
                        members: headers.sorted { $0.key < $1.key }.map {
                            JSONObject.Member(key: JSONKey($0.key), value: .string($0.value))
                        }))),
        ]
    }
}

/// The body of a made-up response.
package enum ReplacementBody: Sendable, Equatable {
    /// Text sent as is, such as an HTML error page.
    case text(String)
    /// A JSON document.
    case json(JSONValue)

    /// The wire form.
    fileprivate var json: JSONValue {
        switch self {
        case .text(let text): .string(text)
        case .json(let value): .string(String(decoding: value.encoded(), as: UTF8.self))
        }
    }
}

/// The condition that releases a held response.
package enum HoldCondition: Sendable, Equatable {
    /// An explicit `release` call of the test.
    case release
    /// The proxy polls `path` on the server (as `token`) until it answers 200, such as the event a nio peer is
    /// about to store.
    case serverAnswers(path: String, token: String?)

    /// The wire form.
    fileprivate var json: JSONValue {
        switch self {
        case .release:
            .null
        case .serverAnswers(let path, let token):
            .object(
                JSONObject(
                    members: [
                        JSONObject.Member(key: "path", value: .string(path)),
                        JSONObject.Member(key: "status", value: .number(JSONNumber(200))),
                    ] + (token.map { [JSONObject.Member(key: "token", value: .string($0))] } ?? [])))
        }
    }
}

/// One change to a JSON response body. Paths are `/` separated keys with `*` for every member or item, so
/// keys that contain dots (`m.relates_to`) stay unambiguous.
package enum JSONRewrite: Sendable, Equatable {
    /// Removes the value.
    case delete(path: String)
    /// Replaces the value.
    case set(path: String, value: JSONValue)
    /// Adds a number to a numeric value.
    case add(path: String, amount: Int)
    /// Negates a boolean, such as `limited`.
    case flip(path: String)
    /// Appends items to an array.
    case append(path: String, values: [JSONValue])
    /// Appends items to the array at a path without `*`, creating the array and the object holding it when the response
    /// left them out (a server may omit an empty array or object; the sweep's `spec-minimum` profile does); everything
    /// above them must exist, so a room the response does not carry is never made up.
    case appendCreating(path: String, values: [JSONValue])
    /// Sets the value at a path without `*`, creating every object on the way that the response left out: the one
    /// change that makes up what the server never sent, such as an invitation to a room the server does not know (a
    /// hostile server's room ID, AA-G17).
    case insert(path: String, value: JSONValue)
    /// Moves the matched member into the object at `to`, such as a joined room into `rooms/leave`.
    case moveKey(path: String, to: String)
    /// Copies the matched member (or `value`) into the object at `to`.
    case copyKey(path: String, to: String, value: JSONValue?)
    /// Removes every empty array.
    case stripEmptyArrays
    /// Moves these top-level keys of the document to its front, in this order (the others keep theirs), so a reader
    /// that streams the body meets them first: `["rooms"]` puts the rooms before `to_device` and `account_data` (BB-A22).
    case keysFirst([String])

    /// The wire form.
    var json: JSONValue {
        switch self {
        case .delete(let path): ["op": "delete", "path": .string(path)]
        case .set(let path, let value): ["op": "set", "path": .string(path), "value": value]
        case .add(let path, let amount): ["op": "add", "path": .string(path), "amount": .number(JSONNumber(amount))]
        case .flip(let path): ["op": "flip", "path": .string(path)]
        case .append(let path, let values): ["op": "append", "path": .string(path), "values": .array(values)]
        case .appendCreating(let path, let values): ["op": "append", "path": .string(path), "values": .array(values), "create": true]
        case .insert(let path, let value): ["op": "insert", "path": .string(path), "value": value]
        case .moveKey(let path, let to): ["op": "move_key", "path": .string(path), "to": .string(to)]
        case .copyKey(let path, let to, let value):
            .object(
                JSONObject(
                    members: [
                        JSONObject.Member(key: "op", value: "copy_key"),
                        JSONObject.Member(key: "path", value: .string(path)),
                        JSONObject.Member(key: "to", value: .string(to)),
                    ] + (value.map { [JSONObject.Member(key: "value", value: $0)] } ?? [])))
        case .stripEmptyArrays: ["op": "strip_empty"]
        case .keysFirst(let keys): ["op": "keys_first", "keys": .array(keys.map(JSONValue.string))]
        }
    }
}
