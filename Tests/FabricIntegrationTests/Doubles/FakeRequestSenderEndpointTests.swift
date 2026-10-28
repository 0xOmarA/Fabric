import FabricAPI
import FabricCore
import FabricJSON
import FabricTestDoubles
import FabricTestTime
import Foundation
import Testing

/// `FakeRequestSender` as a `RequestSender`: endpoints in, scripted answers out as typed values.
struct FakeRequestSenderEndpointTests {
    /// A scripted 200 answer decodes into the endpoint's typed response with the server's date, and the
    /// request the endpoint rendered (method, encoded path, JSON body) is what the sender recorded.
    @Test func scriptedAnswerDecodesIntoTheEndpointResponseAndTheRequestIsRecorded() async throws {
        // Arrange
        let sender = FakeRequestSender(time: ManualTimeSource().timeSource)
        let endpoint = SendMessage(
            roomId: try RoomId("!r:s"), eventType: try EventType("m.room.message"), txnId: try TransactionId("txn1"),
            content: JSONObject(members: [JSONObject.Member(key: "body", value: "hi")]))
        let route = FakeRoute(.put, "/_matrix/client/v3/rooms/%21r%3As/send/m.room.message/txn1")
        let date = Knowledge<ServerInstant>.known(ServerInstant(milliseconds: 1_700_000_000_000))
        await sender.enqueue(
            .response(FakeResponse(status: 200, body: Data("{\"event_id\":\"$e:s\"}".utf8), serverDate: date)), for: route)

        // Act
        let received = try await sender.send(endpoint, scope: .account(try AccountKey(String(repeating: "a", count: 32))), options: SendOptions(trace: .random()))
        let recorded = await sender.requests

        // Assert
        #expect(received.value.eventId.rawValue == "$e:s")
        #expect(received.serverDate == date)
        #expect(received.trace.attempt == 1)
        #expect(recorded == [FakeRequest(.put, route.path, body: Data("{\"body\":\"hi\"}".utf8))])
    }

    /// Scripted error answers classify the way ES 1.3.4 says: 429 with its delay, an expired token with its
    /// `soft_logout`, a locked account, a UIA challenge, a 5xx page, an unknown endpoint and a plain
    /// rejection.
    @Test func scriptedErrorAnswersClassifyByStatusThenBody() async throws {
        // Arrange
        let sender = FakeRequestSender(time: ManualTimeSource().timeSource)
        let endpoint = GetRoomIdByAlias(roomAlias: try RoomAlias("#a:s"))
        let route = FakeRoute(.get, "/_matrix/client/v3/directory/room/%23a%3As")
        let answers: [(Int, String)] = [
            (429, "{\"errcode\":\"M_LIMIT_EXCEEDED\",\"retry_after_ms\":2500}"), (429, "<html>slow down</html>"),
            (401, "{\"errcode\":\"M_UNKNOWN_TOKEN\",\"soft_logout\":true}"), (403, "{\"errcode\":\"M_USER_LOCKED\"}"),
            (401, "{\"flows\":[{\"stages\":[\"m.login.dummy\"]}],\"session\":\"s\"}"), (502, "<html>bad gateway</html>"),
            (404, "<html>nothing</html>"), (404, "{\"errcode\":\"M_NOT_FOUND\",\"error\":\"Room alias not found\"}"),
        ]
        for (status, body) in answers {
            await sender.enqueue(.response(status: status, body: Data(body.utf8)), for: route)
        }
        let scope = RequestScope.account(try AccountKey(String(repeating: "b", count: 32)))

        // Act
        var failures: [NetworkFailure] = []
        for _ in answers {
            do throws(NetworkFailure) {
                _ = try await sender.send(endpoint, scope: scope, options: SendOptions(trace: .random()))
            } catch {
                failures.append(error)
            }
        }

        // Assert
        #expect(
            failures == [
                .rateLimited(retryAfter: .milliseconds(2500)), .rateLimited(retryAfter: nil),
                .authentication(.tokenRejected(generation: .initial, softLogout: .soft)),
                .authentication(.accountRestricted(.locked, reason: nil)),
                .interactiveAuthRequired(UIAChallenge(session: try UIASessionID("s"), flows: [UIAFlow(stages: [.dummy])])),
                .serverUnavailable(status: 502), .rejected(.unrecognized, status: 404), .rejected(.notFound, status: 404),
            ])
    }

    /// A scripted failure class becomes a failure of that class, an unscripted request is a local fault, and
    /// a 200 whose body the model refuses is a protocol violation.
    @Test func scriptedFailuresAndUndecodableBodiesBecomeNetworkFailures() async throws {
        // Arrange
        let sender = FakeRequestSender(time: ManualTimeSource().timeSource)
        let alias = GetRoomIdByAlias(roomAlias: try RoomAlias("#a:s"))
        let aliasRoute = FakeRoute(.get, "/_matrix/client/v3/directory/room/%23a%3As")
        let message = SendMessage(
            roomId: try RoomId("!r:s"), eventType: try EventType("m.room.message"), txnId: try TransactionId("t"), content: JSONObject())
        let messageRoute = FakeRoute(.put, "/_matrix/client/v3/rooms/%21r%3As/send/m.room.message/t")
        await sender.enqueue(.failure(.connectivity), for: aliasRoute)
        await sender.enqueue(.response(status: 200, body: Data("{}".utf8)), for: messageRoute)
        let scope = RequestScope.account(try AccountKey(String(repeating: "c", count: 32)))

        // Act
        let connectivity = await Self.failure(of: alias, sender: sender, scope: scope)
        let undecodable = await Self.failure(of: message, sender: sender, scope: scope)
        let unscripted = await Self.failure(of: alias, sender: sender, scope: scope)

        // Assert
        #expect(connectivity == .connectivity(.noPath))
        #expect(undecodable == .protocolViolation(.malformed(JSONDecodingError(path: [.key("event_id")], failure: .missingKey("event_id")))))
        #expect(unscripted == .localFault(.unclassifiedTransportOutcome))
    }

    /// The failure of one send, which the scripts above guarantee.
    private static func failure<E: Endpoint>(of endpoint: E, sender: FakeRequestSender, scope: RequestScope) async -> NetworkFailure? {
        do throws(NetworkFailure) {
            _ = try await sender.send(endpoint, scope: scope, options: SendOptions(trace: .random()))
            return nil
        } catch {
            return error
        }
    }
}
