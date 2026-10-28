import FabricAPI
import FabricCore
import FabricJSON
import FabricNet
import Foundation
import Testing

/// What a refusal that names a limit or a restriction brings the caller through the production `RequestCoordinator`
/// and its `FailureClassifier` (client-server API "Standard error response", v1.18; "Account locking"; CR-W6-16,
/// CR-W12-72): the error's own members arrive with the typed failure, so the account's health, a send's failure row and
/// the locked views can show the limit's page, the administrator's contact and the server's reason.
struct LimitRefusalTests {
    /// A media ID refused with `403 M_USER_LIMIT_EXCEEDED` arrives with its `info_uri` and `can_upgrade`; one refused with
    /// `M_RESOURCE_LIMIT_EXCEEDED` arrives with its `admin_contact` and message; a `/whoami` refused with the spec's
    /// lock arrives as the lock with the server's reason.
    @Test func refusalsReachTheCallerWithTheirMembers() async throws {
        // Arrange
        let fixture = try CoordinatorFixture(responder: Self.refusals)
        let options = fixture.options()
        let page = try #require(URL(string: "https://example.org/limits"))

        // Act
        let userLimit = await Self.failure { () async throws(NetworkFailure) in
            _ = try await fixture.coordinator.send(CreateContent(), scope: fixture.scope, options: options)
        }
        let resourceLimit = await Self.failure { () async throws(NetworkFailure) in
            _ = try await fixture.coordinator.send(
                SendMessage(roomId: try! RoomId("!r:example.org"), eventType: try! EventType("m.room.message"), txnId: .generate(), content: JSONObject()),
                scope: fixture.scope, options: options)
        }
        let locked = await Self.failure { () async throws(NetworkFailure) in
            _ = try await fixture.coordinator.read(GetTokenOwner(), scope: fixture.scope, options: ReadOptions(base: options))
        }

        // Assert
        #expect(userLimit == .rejected(.userLimitExceeded(UserLimit(info: .page(page), upgrade: .raisable)), status: 403))
        #expect(
            resourceLimit
                == .rejected(.resourceLimitExceeded(ResourceLimit(adminContact: UserText("mailto:admin@example.org"), message: UserText("Limit reached"))), status: 403))
        #expect(locked == .authentication(.accountRestricted(.locked, reason: UserText("Locked by an administrator"))))
    }

    /// The failure `body` throws, none when it returns.
    private static func failure(_ body: () async throws(NetworkFailure) -> Void) async -> NetworkFailure? {
        do throws(NetworkFailure) {
            try await body()
            return nil
        } catch {
            return error
        }
    }

    /// Refuses `create` for a user limit, sends for a resource limit and `/whoami` with the spec's lock.
    private static let refusals: @Sendable (TransportRequest) -> ScriptedReply? = { request in
        let path = request.url.path(percentEncoded: false)
        let json = ["Content-Type": "application/json"]
        if path.hasSuffix("/media/v1/create") {
            return .respond(
                status: 403, headers: json,
                body: Array(#"{"errcode":"M_USER_LIMIT_EXCEEDED","error":"Too many files","info_uri":"https://example.org/limits","can_upgrade":true}"#.utf8))
        }
        if path.contains("/send/") {
            return .respond(
                status: 403, headers: json,
                body: Array(#"{"errcode":"M_RESOURCE_LIMIT_EXCEEDED","error":"Limit reached","admin_contact":"mailto:admin@example.org"}"#.utf8))
        }
        return .respond(
            status: 401, headers: json, body: Array(#"{"errcode":"M_USER_LOCKED","error":"Locked by an administrator","soft_logout":true}"#.utf8))
    }
}
