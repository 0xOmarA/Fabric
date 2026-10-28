import FabricCore
import FabricTestDoubles
import FabricTestTime
import Foundation
import Testing

/// `FakeRequestSender`: scripted answers in order, and a record of what was asked.
struct FakeRequestSenderTests {
    /// Outcomes scripted for one route are answered in order, one request each, and the requests are
    /// recorded in arrival order.
    @Test func scriptedOutcomesAnswerInOrderAndRequestsAreRecorded() async throws {
        // Arrange
        let sender = FakeRequestSender(time: ManualTimeSource().timeSource)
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
        let sender = FakeRequestSender(time: ManualTimeSource().timeSource)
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
        let sender = FakeRequestSender(time: ManualTimeSource().timeSource)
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
        let sender = FakeRequestSender(time: ManualTimeSource().timeSource)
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
    /// A held request is a tracked wait: the task that sent it is idle, so `settle()` returns while it is pending,
    /// and it gets exactly the answer the test gives; the route then answers from the rest of its script.
    @Test func heldRequestWaitsIdleUntilTheTestAnswersIt() async throws {
        // Arrange
        let time = ManualTimeSource()
        let sender = FakeRequestSender(time: time.timeSource)
        let route = FakeRoute(.get, "/sync")
        await sender.enqueueHold(for: route)
        await sender.enqueue(.response(status: 200, body: Data("after".utf8)), for: route)
        let client = time.activity.root("client") { () -> [Data] in
            var bodies: [Data] = []
            for _ in 0..<2 {
                if let response = try? await sender.send(FakeRequest(.get, "/sync")) {
                    bodies.append(response.body)
                }
            }
            return bodies
        }
        await sender.untilPending(atLeast: 1)
        await time.settle()
        let pendingBefore = sender.pendingRequests

        // Act
        let answered = sender.answerPending(route, with: .response(status: 200, body: Data("held".utf8)))
        let bodies = await client.value

        // Assert
        #expect(pendingBefore == [FakeRequest(.get, "/sync")])
        #expect(answered == FakeRequest(.get, "/sync"))
        #expect(bodies == [Data("held".utf8), Data("after".utf8)])
        #expect(sender.pendingRequests.isEmpty)
        #expect(time.activity.snapshot?.live == 0)
    }

    /// Cancelling the task of a held request ends it with `.cancelled` and leaves nothing pending, and answering a route
    /// with nothing pending answers nothing.
    @Test func cancelledHeldRequestThrowsCancelledAndLeavesNothingPending() async throws {
        // Arrange
        let time = ManualTimeSource()
        let sender = FakeRequestSender(time: time.timeSource)
        let route = FakeRoute(.post, "/login")
        await sender.enqueueHold(for: route)
        let client = time.activity.root("client") { () -> FakeRequestFailure? in
            do throws(FakeRequestFailure) {
                _ = try await sender.send(FakeRequest(.post, "/login"))
                return nil
            } catch {
                return error
            }
        }
        await sender.untilPending(atLeast: 1)

        // Act
        client.cancel()
        let failure = await client.value
        let answered = sender.answerPending(route, with: .failure(.connectivity))

        // Assert
        #expect(failure == .cancelled(FakeRequest(.post, "/login")))
        #expect(answered == nil)
        #expect(sender.pendingRequests.isEmpty)
    }
}
