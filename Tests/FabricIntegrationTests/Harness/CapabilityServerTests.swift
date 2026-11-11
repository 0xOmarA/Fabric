import FabricCore
import FabricJSON
import FabricTestHarness
import Foundation
import Testing

/// Self-tests of the capability tests' server side (PLAN W15.2; `CapabilityServer`, `CapabilityCounterpart`), each
/// against a tenant of the process's shared tuwunel: what a capability test reads at tuwunel and at a counterpart is all
/// of it and only what it asked for, and a leak of another tenant's token fails the test at its end.
struct CapabilityServerTests {
    /// The messages a room needs for `history(of:as:)` to read more than one `/messages` page of 100 events.
    static let messageCount = 120

    /// A room with more events than one page holds: `history(of:as:)` pages back to the room's creation and returns
    /// every event once, oldest first. Paging is bounded: a read limited to one page fails naming the room and the token
    /// the next page would have started from, so a read that never reaches the start fails within its pages, never
    /// hangs.
    @Test func historyPagesPastOneHundredEventsStopsAtTheRoomsStartAndFailsPastItsPageLimit() async throws {
        // Arrange
        let server = try await CapabilityServer.open(test: #function, file: #fileID)
        let bob = try await server.counterpart(prefix: "bob")
        let room = try await bob.createRoom(named: "Long", members: [])
        let sent = (1...Self.messageCount).map { "message \($0)" }
        let escaped = try #require(room.rawValue.addingPercentEncoding(withAllowedCharacters: .alphanumerics))
        for (index, body) in sent.enumerated() {
            let path = "/_matrix/client/v3/rooms/\(escaped)/send/m.room.message/history-\(index)"
            _ = try await server.tenant.request(RawAdminRequest(method: .put, path: path, body: ["msgtype": "m.text", "body": .string(body)]), as: bob.account)
                .requiring(status: 200..<300, path: path)
        }

        // Act
        let history = try await server.history(of: room, as: bob.account)
        let limited: HarnessFailure?
        do throws(HarnessFailure) {
            _ = try await server.history(of: room, as: bob.account, pageLimit: 1)
            limited = nil
        } catch {
            limited = error
        }
        try await server.close()

        // Assert
        let past: (what: String, pages: Int, token: String)? =
            if case .pagedPast(let what, let pages, let token)? = limited { (what, pages, token) } else { nil }
        #expect(past?.what == "the history of \(room.rawValue)", "a read limited to one page ended with \(String(describing: limited))")
        #expect(past?.pages == 1)
        #expect(past?.token.isEmpty == false)
        #expect(history.count > 100)
        #expect(history.first?.type == "m.room.create")
        #expect(history.filter { $0.type == "m.room.message" }.compactMap(\.body) == sent)
        #expect(Set(history.map(\.event)).count == history.count)
    }

    /// A request through one of the server's listeners that carries the token of a user another tenant registered (and
    /// claimed at the proxy host through a listener of its own) is refused, and fails the server's close with the number
    /// of such requests, after every listener closed.
    @Test func closeReportsTheRequestsAListenerRefusedForAnotherTenantsToken() async throws {
        // Arrange
        let server = try await CapabilityServer.open(test: #function, file: #fileID)
        let listener = try await server.openListener()
        let theirs = try await ServerFarm.shared.tenant()
        let theirListener = try await theirs.proxy(clock: .virtual)
        let carol = try await theirs.registerUser(prefix: "carol")
        let whoami = RawAdminRequest(method: .get, path: "/_matrix/client/v3/account/whoami")
        let refused = try await HarnessHTTP(baseURL: listener.url).send(whoami, bearer: carol.accessToken)
        await theirListener.stop()

        // Act
        let closed: CapabilityServerFailure?
        do throws(CapabilityServerFailure) {
            try await server.close()
            closed = nil
        } catch {
            closed = error
        }

        // Assert
        #expect(refused.status == 500)
        #expect(closed == .foreignTokens(1))
    }

    /// A server whose listeners carried only its own users' tokens closes cleanly.
    @Test func closeOfAServerThatKeptToItsOwnTokensSucceeds() async throws {
        // Arrange
        let server = try await CapabilityServer.open(test: #function, file: #fileID)
        let listener = try await server.openListener()
        let alice = try await server.registerUser(prefix: "alice")
        let whoami = RawAdminRequest(method: .get, path: "/_matrix/client/v3/account/whoami")
        let answered = try await HarnessHTTP(baseURL: listener.url).send(whoami, bearer: alice.accessToken)

        // Act
        let closed: CapabilityServerFailure?
        do throws(CapabilityServerFailure) {
            try await server.close()
            closed = nil
        } catch {
            closed = error
        }

        // Assert
        #expect(answered.status == 200)
        #expect(closed == nil)
    }

    /// A counterpart in two rooms reads, for one room, only that room's messages, though its sync received both.
    @Test func counterpartMessagesInARoomAreOnlyThatRoomsMessages() async throws {
        // Arrange
        let server = try await CapabilityServer.open(test: #function, file: #fileID)
        let bob = try await server.counterpart(prefix: "bob")
        let alice = try await server.counterpart(prefix: "alice")
        let plans = try await bob.createRoom(named: "Plans", members: [alice.account])
        let lunch = try await bob.createRoom(named: "Lunch", members: [alice.account])
        let inPlans = try await bob.sendText("Offsite on Friday", to: plans)
        let inLunch = try await bob.sendText("Noodles at noon", to: lunch)

        // Act
        let read = try await alice.messages(in: plans)
        let other = try await alice.messages(in: lunch)
        try await server.close()

        // Assert
        #expect(read.map(\.event) == [inPlans])
        #expect(read.map(\.body) == ["Offsite on Friday"])
        #expect(other.map(\.event) == [inLunch])
    }
}
