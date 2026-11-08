import FabricAPI
import FabricCore
import FabricNet
import Foundation
import Testing

/// A server that refuses a guest's token-less read (ES 1.2.7, 1.4.7; EI T6): the coordinator sends the optional-token
/// reads of a guest without `Authorization` (`GuestRuleTests`), so a `401 M_MISSING_TOKEN` to one of them says nothing
/// about the guest's token. The coordinator hands the refusal to its caller as the rejection it is and never reports a
/// rejected token, so no refresh and no soft logout follow and the account stays as it was. That tuwunel answers so is
/// `GuestServerInteropTests`' fact; how the window words it is `GuestCapabilityTests`'.
@Suite(.serialized)
struct GuestTokenlessRefusalTests {
    /// The guest reads the public room directory and a member's profile; the server answers both `401 M_MISSING_TOKEN`.
    /// Each read reached the transport once, without a token, and failed `rejected(M_MISSING_TOKEN, 401)`; the
    /// credentials saw no token rejection. (A rejection reported anyway is answered `softLoggedOut`, so a coordinator that
    /// reports one ends the read with that instead of waiting for an owner's refresh.)
    @Test func aGuestsTokenlessReadsTheServerRefusesEndAsRejectionsAndReportNoTokenRejection() async throws {
        // Arrange
        let credentials = ScriptedCredentials()
        credentials.set(.token(AccessToken("guest-token"), .initial, .guest))
        credentials.scriptRecoveries([.softLoggedOut, .softLoggedOut])
        let fixture = try CoordinatorFixture(credentials: credentials) { _ in
            .respond(status: 401, headers: ["Content-Type": "application/json"], body: Array(#"{"errcode":"M_MISSING_TOKEN","error":"Missing token"}"#.utf8))
        }
        let member = try UserId("@hosty:fabric.test")

        // Act
        let directory = await Self.failure { () async throws(NetworkFailure) in
            _ = try await fixture.coordinator.read(GetPublicRooms(limit: 30), scope: fixture.scope, options: ReadOptions(base: fixture.options()))
        }
        let profile = await Self.failure { () async throws(NetworkFailure) in
            _ = try await fixture.coordinator.read(GetUserProfile(userId: member), scope: fixture.scope, options: ReadOptions(base: fixture.options()))
        }
        let requests = fixture.transport.requests

        // Assert
        #expect(directory == NetworkFailure.rejected(.missingToken, status: 401))
        #expect(profile == NetworkFailure.rejected(.missingToken, status: 401))
        #expect(requests.map(\.authorization) == [.none, .none])
        #expect(requests.map { $0.url.path(percentEncoded: false) } == ["/_matrix/client/v3/publicRooms", "/_matrix/client/v3/profile/@hosty:fabric.test"])
        #expect(credentials.rejections.isEmpty)
    }

    /// The failure `read` ended with, nil when it succeeded.
    private static func failure(_ read: () async throws(NetworkFailure) -> Void) async -> NetworkFailure? {
        do throws(NetworkFailure) {
            try await read()
            return nil
        } catch {
            return error
        }
    }
}
