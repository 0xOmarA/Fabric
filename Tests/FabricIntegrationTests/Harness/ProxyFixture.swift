import Foundation

import FabricJSON
import FabricTestHarness

/// A tuwunel instance, a user with a room of messages, and a proxy in front of the server.
///
/// `direct` talks to the server; `viaProxy` talks to the proxy, so a test sends the same request both ways and
/// compares what the proxy changed.
struct ProxyFixture: Sendable {
    /// The server.
    let instance: TuwunelInstance
    /// The proxy in front of it.
    let proxy: FaultProxy
    /// The user who owns the room.
    let alice: TestAccount
    /// A client of the server itself.
    let direct: HarnessHTTP
    /// A client of the proxy.
    let viaProxy: HarnessHTTP

    /// Runs `body` with a fresh fixture, whose proxy logs the last `logLimit` requests, and tears everything down
    /// afterwards.
    static func with<Result>(
        clock: ProxyClock = .real, logLimit: Int = FaultProxy.defaultLogLimit, body: (ProxyFixture) async throws -> Result
    ) async throws -> Result {
        let instance = try await TuwunelInstance.start(InstanceVariant(suite: "proxy"))
        let proxy: FaultProxy
        let alice: TestAccount
        do {
            proxy = try await FaultProxy.start(upstream: instance.baseURL, clock: clock, logLimit: logLimit)
            alice = try await instance.registerUser(prefix: "alice")
        } catch {
            await instance.stop(retaining: .keep)
            throw error
        }
        let fixture = ProxyFixture(
            instance: instance, proxy: proxy, alice: alice, direct: HarnessHTTP(baseURL: instance.baseURL),
            viaProxy: HarnessHTTP(baseURL: proxy.url))
        let result: Result
        do {
            result = try await body(fixture)
        } catch {
            await proxy.stop()
            await instance.stop(retaining: .keep)
            throw error
        }
        await proxy.stop()
        await instance.stop()
        return result
    }

    /// Creates a room as `alice` and returns its ID.
    func createRoom(name: String) async throws -> String {
        let response = try await direct.send(
            RawAdminRequest(method: .post, path: "/_matrix/client/v3/createRoom", body: ["name": .string(name)]),
            bearer: alice.accessToken
        ).requiring(status: 200..<300, path: "createRoom")
        return try response.document().root.decode(String.self, at: "room_id")
    }

    /// Sends a text message as `alice` and returns its event ID.
    @discardableResult
    func send(_ body: String, to room: String) async throws -> String {
        let transaction = UUID().uuidString
        let response = try await direct.send(
            RawAdminRequest(
                method: .put, path: "/_matrix/client/v3/rooms/\(room)/send/m.room.message/\(transaction)",
                body: ["msgtype": "m.text", "body": .string(body)]),
            bearer: alice.accessToken
        ).requiring(status: 200..<300, path: "send")
        return try response.document().root.decode(String.self, at: "event_id")
    }

    /// A `/sync` request as `alice`; `since` continues a previous sync.
    func syncRequest(since: String? = nil, timeout: Int = 0) -> RawAdminRequest {
        RawAdminRequest(
            method: .get, path: "/_matrix/client/v3/sync",
            query: ["timeout": String(timeout)].merging(since.map { ["since": $0] } ?? [:]) { first, _ in first })
    }

    /// The `next_batch` of a response to a `/sync`.
    func nextBatch(of response: RawJSONResponse) throws -> String {
        try response.document().root.decode(String.self, at: "next_batch")
    }
}
