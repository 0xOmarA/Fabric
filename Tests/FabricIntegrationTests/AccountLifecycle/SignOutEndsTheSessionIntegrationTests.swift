import FabricAPI
import FabricAccount
import FabricCore
import FabricNet
import FabricTestHarness
import FabricTestScratchTesting
import FabricTestTime
import Foundation
import Testing

/// Signing out of a password session whose access token expired before the logout went out, against tuwunel and
/// Synapse (H-1): the fault proxy answers every request carrying the old token `401 M_UNKNOWN_TOKEN` with `soft_logout`,
/// as both servers answer an expired token, while the device still exists at the server. The oracle is the server's own
/// device list, read by another session of the user signed in straight at the server. The coordinator sends a refresh
/// only once the network path has been up for 5 s on its clock, which the test moves.
@Suite(.serialized, .scratchDirectory)
struct SignOutEndsTheSessionIntegrationTests {
    /// tuwunel issuing refresh tokens (hour-long access tokens; the proxy expires them), and Synapse's defaults, which
    /// issue a refresh token to a login that asks for one.
    static func configuration(of homeserver: HomeserverKind) -> ServerConfiguration {
        switch homeserver {
        case .tuwunel: ServerConfiguration(tokens: .shortLived(access: .seconds(3_600), refresh: .seconds(7_200), grace: .zero, expiredRefresh: .softLogout))
        case .synapse: .standard
        }
    }

    /// The token expired while the Mac was offline after the sign-out: the journal wipes locally, and once online its
    /// logout meets `soft_logout`, it renews the token at the server and ends the session with the new one. The server no
    /// longer lists the device; counting the first answer as ended would leave it listed.
    @Test(arguments: [HomeserverKind.tuwunel, .synapse])
    func anExpiredTokenIsRenewedAndTheServerNoLongerListsTheDevice(_ homeserver: HomeserverKind) async throws {
        try await LogoutScenario.with(homeserver: homeserver, configuration: Self.configuration(of: homeserver)) { scenario in
            // Arrange
            let device = try await scenario.signInRefreshable("expired")
            let listedBefore = try await scenario.listedDevices(of: device)
            await scenario.observe(.pathUnsatisfied)
            let journal = scenario.journal()
            _ = try await journal.beginLogout(device.account, consent: scenario.consent(device))
            let finished = scenario.time.activity.root("journal.resume") { await journal.resume(device.account) }
            _ = await PendingWaits.shared.awaiting("the journal's offline work goes idle at the server logout") {
                await scenario.time.activity.idle()
            }
            try await scenario.proxy.expireAccessToken(device.user.accessToken, logout: .soft)

            // Act
            await scenario.observe(.pathSatisfied(PrimaryInterface(name: "en0")))
            _ = await PendingWaits.shared.awaiting("the logout meets the expired token and the refresh waits for a stable path") {
                await scenario.time.activity.idle()
            }
            await scenario.time.advance(by: .seconds(5))
            _ = await PendingWaits.shared.awaiting("the journal's online work goes idle") {
                await scenario.time.activity.idle()
            }
            let row = try await scenario.registry.account(device.account)
            let exchanges = try await scenario.proxy.log().map { "\($0.method) \($0.path) \($0.status.map(String.init) ?? "-")" }
            finished.cancel()
            let progress = await finished.value
            let listedAfter = try await scenario.listedDevices(of: device)

            // Assert
            #expect(listedBefore.contains(device.user.deviceID.rawValue))
            #expect(row == .confirmedAbsent, "the journal did not finish; the proxy saw \(exchanges)")
            #expect(progress == .completed(.sessionEnded))
            #expect(!listedAfter.contains(device.user.deviceID.rawValue))
            #expect(try await scenario.remains(of: device) == .nothing)
        }
    }

    /// A session the server soft-logged-out with no refresh token to renew it: the journal does not finish, keeps the
    /// pending-logout item, lists the account as a session the server still lists, and waits to try again; the server
    /// still lists the device.
    @Test(arguments: [HomeserverKind.tuwunel, .synapse])
    func aSoftLoggedOutSessionWithNothingToRenewItIsNotCountedAsEnded(_ homeserver: HomeserverKind) async throws {
        try await LogoutScenario.with(homeserver: homeserver, configuration: Self.configuration(of: homeserver)) { scenario in
            // Arrange
            let device = try await scenario.signIn("soft")
            try await scenario.proxy.expireAccessToken(device.user.accessToken, logout: .soft)
            let journal = scenario.journal()
            _ = try await journal.beginLogout(device.account, consent: scenario.consent(device))

            // Act
            let drive = scenario.time.activity.root("journal.resume") { await journal.resume(device.account) }
            _ = await PendingWaits.shared.awaiting("the journal parks in the pause after the soft logout") {
                await scenario.time.activity.idle()
            }
            let unended = try await scenario.logouts.signOutNotices(among: try await scenario.registry.accounts()).map(\.user)
            let remains = try await scenario.remains(of: device)
            let listed = try await scenario.listedDevices(of: device)
            drive.cancel()
            let progress = await drive.value

            // Assert
            #expect(unended == [device.user.userID])
            #expect(remains.pendingItem && remains.pendingRow && !remains.directory)
            #expect(listed.contains(device.user.deviceID.rawValue))
            #expect(progress == .waiting(.cancelled))
        }
    }
}
