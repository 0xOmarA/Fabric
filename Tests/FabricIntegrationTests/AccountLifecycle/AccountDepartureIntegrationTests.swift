import FabricAPI
import FabricAccount
import FabricCore
import FabricJSON
import FabricNet
import FabricTestHarness
import FabricTestScratchTesting
import FabricTestTime
import Foundation
import Testing

/// Deactivation and "Sign out everywhere" against tuwunel (EI 3.1; `account_deactivation.yaml`, `logout.yaml`):
/// the operation runs as its intent through the engine (UIA answered by the sheet), and once it succeeded the
/// account enters the logout journal with the confirmation's consent, which then wipes everything local. L1:
/// tuwunel decides whether each token still works.
@Suite(.scratchDirectory)
struct AccountDepartureIntegrationTests {
    /// `account.deactivate` asks for the password; the answered request carries `erase: true` and goes out in the
    /// same UIA session; tuwunel deactivates the account and refuses the device's token; the account enters the
    /// journal at `stoppingOwners`, and the journal completes with nothing local left (its server logout finds the
    /// token ended).
    @Test
    func deactivationThroughUiaEntersTheLogoutJournal() async throws {
        try await LogoutScenario.with { scenario in
            // Arrange
            let device = try await scenario.signIn("leaver")
            let sender = try scenario.sender(for: device)
            let runner = try await EngineOperationRunner.make(
                account: device.account, user: device.user.userID, homeserver: scenario.homeserver, sender: sender, time: scenario.time)
            let departure = AccountDeparture(
                account: device.account, runner: runner, journal: scenario.journal(), session: RegistrySessionWatch(registry: scenario.registry, signals: scenario.signals),
                time: scenario.time.timeSource)
            let acceptedBefore = try await scenario.tokenAccepted(device)
            let unbind = DepartureReceipt.identityServerUnbind(.noSupport)

            // Act
            let outcome = await departure.depart(
                DeactivateAccountOperation(erasure: .eraseContent), consent: scenario.consent(device), responder: PasswordSheet(password: device.user.password))
            let stage = try await scenario.registry.account(device.account)
            let progress = await scenario.journal().resume(device.account)

            // Assert
            let bodies = try sender.requests(.deactivateAccount).map { try JSONDocument.parse($0.body).root }
            let proxied = try await scenario.proxy.log().filter { $0.method == "POST" && $0.path == "/_matrix/client/v3/account/deactivate" }
            guard case .found(let row) = stage else {
                Issue.record("the account row was gone after the departure")
                return
            }
            #expect(acceptedBefore)
            #expect(outcome == .journalEntered(.loggingOut(.stoppingOwners), unbind))
            #expect(row.stage == .loggingOut(.stoppingOwners))
            #expect(proxied.map(\.status) == [401, 200])
            #expect(try bodies.map { try $0.decode(Bool.self, at: "erase") } == [true, true])
            #expect(try bodies.last?.member("auth").decode(String.self, at: "type") == "m.login.password")
            #expect(try await scenario.tokenAccepted(device) == false)
            #expect(progress == .completed(.sessionEnded))
            #expect(try await scenario.remains(of: device) == .nothing)
        }
    }

    /// `account.logoutAll` ends every session of the user: this device's token and the token of the user's other
    /// device are both refused afterwards; the account enters the journal and the journal completes with nothing
    /// local left.
    @Test
    func signOutEverywhereRefusesEveryTokenAndEntersTheLogoutJournal() async throws {
        try await LogoutScenario.with { scenario in
            // Arrange
            let device = try await scenario.signIn("everywhere")
            let other = try await scenario.secondDevice(of: device)
            let sender = try scenario.sender(for: device)
            let runner = try await EngineOperationRunner.make(
                account: device.account, user: device.user.userID, homeserver: scenario.homeserver, sender: sender, time: scenario.time)
            let departure = AccountDeparture(
                account: device.account, runner: runner, journal: scenario.journal(), session: RegistrySessionWatch(registry: scenario.registry, signals: scenario.signals),
                time: scenario.time.timeSource)
            let acceptedBefore = [try await scenario.tokenAccepted(device), try await scenario.tokenAccepted(other)]

            // Act
            let outcome = await departure.depart(LogoutAllOperation(), consent: scenario.consent(device), responder: PasswordSheet(password: device.user.password))
            let acceptedAfter = [try await scenario.tokenAccepted(device), try await scenario.tokenAccepted(other)]
            let progress = await scenario.journal().resume(device.account)

            // Assert
            #expect(acceptedBefore == [true, true])
            #expect(outcome == .journalEntered(.loggingOut(.stoppingOwners), .notReported))
            #expect(sender.requests(.logoutAll).count == 1)
            #expect(acceptedAfter == [false, false])
            #expect(progress == .completed(.sessionEnded))
            #expect(try await scenario.remains(of: device) == .nothing)
        }
    }
}

/// The departure parts of the logout scenario.
extension LogoutScenario {
    /// A coordinator sending as `device` through the proxy on the scenario's clocks, recording request bodies.
    func sender(for device: SignedInDevice) throws -> HoldingSender {
        HoldingSender(
            upstream: RequestCoordinator(
                configuration: CoordinatorConfiguration(
                    accounts: SingleAccount(account: device.account, homeserver: homeserver),
                    credentials: StaticToken(token: AccessToken(device.user.accessToken)), transport: URLSessionTransport(appVersion: "test"),
                    time: time.timeSource, spill: .memoryOnly)))
    }

    /// Another device of `device`'s user, signed in with the password directly on tuwunel.
    func secondDevice(of device: SignedInDevice) async throws -> SignedInDevice {
        let localpart = String(device.user.userID.rawValue.dropFirst().prefix { $0 != ":" })
        let response = try await server.request(
            RawAdminRequest(
                method: .post, path: "/_matrix/client/v3/login",
                body: [
                    "type": "m.login.password", "identifier": ["type": "m.id.user", "user": .string(localpart)], "password": .string(device.user.password),
                ]),
            as: nil
        ).requiring(status: 200..<300, path: "login")
        let root = try response.document().root
        let user = TestAccount(
            userID: device.user.userID, deviceID: try DeviceId(try root.decode(String.self, at: "device_id")),
            accessToken: try root.decode(String.self, at: "access_token"), password: device.user.password)
        return SignedInDevice(user: user, account: try AccountKey("ffeeddccbbaa99887766554433221100"), store: device.store)
    }
}
