import FabricCore
import FabricTestDoubles
import Foundation
import Testing

/// `FakeRequestSender`: scripted answers in order, and a record of what was asked.
struct FakeRequestSenderTests {
    /// Outcomes scripted for one route are answered in order, one request each, and the requests are
    /// recorded in arrival order.
    @Test func scriptedOutcomesAnswerInOrderAndRequestsAreRecorded() async throws {
        // Arrange
        let sender = FakeRequestSender()
        let route = FakeRoute(.get, "/sync")
        await sender.enqueue(.response(status: 200, body: Data("first".utf8)), for: route)
        await sender.enqueue(.response(status: 200, body: Data("second".utf8)), for: route)

        // Act
        let first = try await sender.send(FakeRequest(.get, "/sync"))
        let second = try await sender.send(FakeRequest(.get, "/sync"))
        let recorded = await sender.requests

        // Assert
        #expect(first.body == Data("first".utf8))
        #expect(second.body == Data("second".utf8))
        #expect(second.status == 200)
        #expect(recorded == [FakeRequest(.get, "/sync"), FakeRequest(.get, "/sync")])
    }

    /// A request nobody scripted fails with the request attached, and so does a request after the script
    /// is spent.
    @Test func unscriptedRequestFailsInsteadOfInventingAnAnswer() async throws {
        // Arrange
        let sender = FakeRequestSender()
        let route = FakeRoute(.put, "/send")
        await sender.enqueue(.response(status: 200, body: Data()), for: route)
        let request = FakeRequest(.put, "/send", body: Data("{}".utf8))
        _ = try await sender.send(request)

        // Act
        let spent = await #expect(throws: FakeRequestFailure.self) { try await sender.send(request) }
        let other = await #expect(throws: FakeRequestFailure.self) {
            try await sender.send(FakeRequest(.get, "/other"))
        }

        // Assert
        #expect(spent == .unscripted(request))
        #expect(other == .unscripted(FakeRequest(.get, "/other")))
    }

    /// A route scripted as `always` keeps answering, and a failure outcome throws its class.
    @Test func alwaysOutcomeRepeatsAndFailureOutcomeThrowsItsClass() async throws {
        // Arrange
        let sender = FakeRequestSender()
        let ok = FakeRoute(.get, "/versions")
        let down = FakeRoute(.post, "/login")
        let date = ServerInstant(milliseconds: 1_760_000_000_000)
        await sender.enqueue(
            .response(FakeResponse(status: 200, body: Data("v".utf8), serverDate: .known(date))), for: ok,
            delivery: .always)
        await sender.enqueue(.failure(.connectivity), for: down)

        // Act
        let first = try await sender.send(FakeRequest(.get, "/versions"))
        let second = try await sender.send(FakeRequest(.get, "/versions"))
        let failure = await #expect(throws: FakeRequestFailure.self) {
            try await sender.send(FakeRequest(.post, "/login"))
        }

        // Assert
        #expect(first == second)
        #expect(first.serverDate == .known(date))
        #expect(failure == .failed(.connectivity))
    }

    /// Requests can be read back per route.
    @Test func requestsAreFilteredByRoute() async throws {
        // Arrange
        let sender = FakeRequestSender()
        let sync = FakeRoute(.get, "/sync")
        let send = FakeRoute(.put, "/send")
        await sender.enqueue(.response(status: 200, body: Data()), for: sync, delivery: .always)
        await sender.enqueue(.response(status: 200, body: Data()), for: send, delivery: .always)
        _ = try await sender.send(FakeRequest(.get, "/sync"))
        _ = try await sender.send(FakeRequest(.put, "/send", body: Data("a".utf8)))
        _ = try await sender.send(FakeRequest(.put, "/send", body: Data("b".utf8)))

        // Act
        let sends = await sender.requests(to: send)

        // Assert
        #expect(sends.map(\.body) == [Data("a".utf8), Data("b".utf8)])
    }
}
