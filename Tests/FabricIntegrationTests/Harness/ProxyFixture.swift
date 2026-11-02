import Foundation

import FabricJSON
import FabricTestHarness

/// A canned upstream and a listener of the shared fault proxy in front of it (ES 1.13.3): the fixture of the proxy's
/// fault, log, counter and profile self-tests.
///
/// The proxy's rules, log, counters and profiles need an upstream that answers known bytes, not tuwunel's behaviour,
/// so the fixture starts no server, registers nobody and takes no pool slot. `direct` talks to the upstream and
/// `viaProxy` to the listener, so a test sends the same request both ways and compares what the proxy changed, and the
/// upstream's request log is the server's view: "the server never saw it" and "the server got it once" are exact
/// counts. The listener runs on the virtual clock unless a test asks otherwise, so a delay, throttle or hold moves
/// only when the test advances it.
struct ProxyFixture: Sendable {
    /// The versions endpoint, which needs no account.
    static let versionsPath = "/_matrix/client/versions"
    /// The request for it.
    static let versions = RawAdminRequest(method: .get, path: versionsPath)
    /// The upstream's answer to it: long enough that a cut at 20 bytes leaves most of it out.
    static let versionsBody: JSONValue = [
        "versions": ["r0.6.1", "v1.1", "v1.2", "v1.3", "v1.4", "v1.5", "v1.6", "v1.7", "v1.8", "v1.9", "v1.10", "v1.11"],
        "unstable_features": ["org.matrix.msc3575": true],
    ]
    /// The upstream's route for it, which every fixture serves.
    static let versionsRoute = CannedRoute(method: .get, path: versionsPath, response: .json(versionsBody))
    /// The `/sync` path.
    static let syncPath = "/_matrix/client/v3/sync"

    /// The upstream.
    let upstream: CannedUpstream
    /// The listener in front of it.
    let proxy: FaultProxy
    /// A client of the upstream itself.
    let direct: HarnessHTTP
    /// A client of the listener.
    let viaProxy: HarnessHTTP

    /// Runs `body` with a fresh upstream serving `/versions` and `routes` (checked in that order) and a listener on
    /// `clock` whose log holds the last `logLimit` requests, and stops both afterwards whatever `body` does.
    static func with<Result>(
        clock: ProxyClock = .virtual, logLimit: Int = FaultProxy.defaultLogLimit, routes: [CannedRoute] = [],
        body: (ProxyFixture) async throws -> Result
    ) async throws -> Result {
        let upstream = try await CannedUpstream.start(routes: [versionsRoute] + routes)
        let proxy: FaultProxy
        do {
            proxy = try await FaultProxy.start(upstream: upstream.url, clock: clock, logLimit: logLimit)
        } catch {
            upstream.stop()
            throw error
        }
        let fixture = ProxyFixture(
            upstream: upstream, proxy: proxy, direct: HarnessHTTP(baseURL: upstream.url), viaProxy: HarnessHTTP(baseURL: proxy.url))
        let result: Result
        do {
            result = try await body(fixture)
        } catch {
            await proxy.stop()
            upstream.stop()
            throw error
        }
        await proxy.stop()
        upstream.stop()
        return result
    }

    /// The requests the upstream received for `path`, in arrival order.
    func upstreamRequests(for path: String) -> [CannedRequest] {
        upstream.requests.filter { $0.path == path }
    }

    /// A `/sync` request; `since` continues a previous sync.
    static func syncRequest(since: String? = nil) -> RawAdminRequest {
        RawAdminRequest(
            method: .get, path: syncPath, query: ["timeout": "0"].merging(since.map { ["since": $0] } ?? [:]) { first, _ in first })
    }

    /// A route answering every `/sync` with `document`.
    static func syncRoute(_ document: JSONValue) -> CannedRoute {
        CannedRoute(method: .get, path: syncPath, response: .json(document))
    }

    /// A text message event as a server sends it in a timeline.
    static func message(
        id: String, body: String, sender: String = "@alice:fabric.test", timestamp: Int, age: Int? = nil
    ) -> JSONValue {
        var event: JSONObject = [
            "type": "m.room.message", "event_id": .string(id), "sender": .string(sender),
            "origin_server_ts": .number(JSONNumber(timestamp)), "content": ["msgtype": "m.text", "body": .string(body)],
        ]
        if let age {
            event["unsigned"] = ["age": .number(JSONNumber(age))]
        }
        return .object(event)
    }

    /// The membership state event of `user` in a room.
    static func member(_ user: String, id: String, timestamp: Int) -> JSONValue {
        [
            "type": "m.room.member", "state_key": .string(user), "sender": .string(user), "event_id": .string(id),
            "origin_server_ts": .number(JSONNumber(timestamp)), "content": ["membership": "join"],
        ]
    }

    /// A `/sync` body with one joined room `room` holding `state` and a timeline of `timeline`, `limited` as given.
    static func syncBody(room: String, state: [JSONValue] = [], timeline: [JSONValue], limited: Bool = false) -> JSONValue {
        [
            "next_batch": "s2",
            "rooms": [
                "join": .object([
                    JSONKey(room): [
                        "state": ["events": .array(state)],
                        "timeline": ["events": .array(timeline), "limited": .bool(limited), "prev_batch": "p1"],
                    ]
                ])
            ],
        ]
    }
}
