import Foundation
import Testing

import FabricCore
import FabricJSON
import Synchronization
@testable import FabricTestHarness

/// Tests that tuwunel accepts the configuration each variant field produces and behaves as the field says. Every server
/// is a farm server (`ServerFarm`, a tenant on the configuration's shared server), so no case waits for a slot of the
/// pool; the one configuration no tenant may share runs on a slot of a pool of its own.
struct InstanceVariantTests {
    /// The server answers `/versions` under every optional field, one case per field, so a mistyped key or value shows
    /// as a server that refuses its configuration.
    @Test(arguments: OptionalField.allCases)
    func serverStartsUnderEveryOptionalVariantField(_ field: OptionalField) async throws {
        // Arrange
        let configuration = field.configuration
        let versions = RawAdminRequest(method: .get, path: "/_matrix/client/versions")

        // Act
        let status = try await Self.status(of: versions, under: configuration)

        // Assert
        #expect(status == 200)
    }

    /// The status `request` gets from a server of `configuration`: a farm tenant's when the configuration is shared, else
    /// that of an instance started on the slot of a one-slot pool of the call's own and stopped afterwards.
    private static func status(of request: RawAdminRequest, under configuration: ServerConfiguration) async throws -> Int {
        switch configuration.sharing {
        case .shared:
            return try await ServerFarm.shared.tenant(configuration).request(request, as: nil).status
        case .exclusive:
            let pool = HarnessPool(environment: HarnessEnvironment(variables: ProcessInfo.processInfo.environment.merging(["FABRIC_MAX_SERVERS": "1"]) { _, new in new }))
            let instance = try await TuwunelInstance.start(
                InstanceVariant(suite: "variants", configuration: configuration), using: await pool.acquire())
            let status: Int
            do {
                status = try await instance.request(request, as: nil).status
            } catch {
                await instance.stop(retaining: .keep)
                throw error
            }
            await instance.stop()
            return status
        }
    }

    /// Short-lived tokens reach the server: the login response advertises the access token's lifetime and a refresh
    /// token.
    @Test func shortLivedTokenVariantMakesLoginReturnAnExpiry() async throws {
        // Arrange
        let tenant = try await ServerFarm.shared.tenant(OptionalField.shortLivedTokens.configuration)
        let account = try await tenant.registerUser(prefix: "tokens")
        let login = RawAdminRequest(
            method: .post, path: "/_matrix/client/v3/login",
            body: [
                "type": "m.login.password", "identifier": ["type": "m.id.user", "user": .string(account.userID.rawValue)],
                "password": .string(account.password), "refresh_token": true,
            ])

        // Act
        let response = try await tenant.request(login, as: nil)

        // Assert
        let root = try response.document().root
        #expect(response.status == 200)
        #expect(try root.decode(Int64.self, at: "expires_in_ms") <= 30_000)
        #expect(try root.decode(String.self, at: "refresh_token").isEmpty == false)
    }

    /// A server with a 10 MiB request limit advertises it, accepts a small upload and refuses a body one byte over the
    /// limit with 413. The large request goes over a connection of its own that reads the answer while it writes, since
    /// the server answers once it has read the limit and closes the connection on the rest: the status line arrives
    /// whether or not the last byte could still be written.
    @Test func uploadLimitVariantAdvertisesItsLimitAndRefusesABodyOneByteOver() async throws {
        // Arrange
        let limit = 10 * 1024 * 1024
        let tenant = try await ServerFarm.shared.tenant(OptionalField.uploadLimit.configuration)
        let account = try await tenant.registerUser(prefix: "upload")
        let small = RawAdminRequest(
            method: .post, path: "/_matrix/media/v3/upload", upload: .init(data: Data(count: 1024), contentType: "application/octet-stream"))

        // Act
        let config = try await tenant.request(RawAdminRequest(method: .get, path: "/_matrix/client/v1/media/config"), as: account)
        let accepted = try await tenant.request(small, as: account)
        let refused = await RawUpload.send(
            path: "/_matrix/media/v3/upload", bodyBytes: limit + 1, token: account.accessToken, to: tenant.serverURL)

        // Assert
        #expect(try config.document().root.decode(Int.self, at: "m.upload.size") == limit)
        #expect(accepted.status == 200)
        #expect(refused == .answered(status: 413))
    }

    /// A legacy SSO server starts with a native OAuth server as its identity provider and answers the login flows with
    /// an SSO flow. Both are farm servers, so the test never holds one slot while it waits for another.
    @Test func ssoVariantStartsAgainstAnUpstreamNativeOAuthInstance() async throws {
        // Arrange
        let upstream = try await ServerFarm.shared.tenant(OptionalField.nativeOAuth.configuration)
        let downstream = try await ServerFarm.shared.tenant(ServerConfiguration(sso: .upstream(issuer: upstream.serverURL)))

        // Act
        let flows = try await downstream.request(RawAdminRequest(method: .get, path: "/_matrix/client/v3/login"), as: nil)

        // Assert
        #expect(flows.status == 200)
        #expect(flows.text.contains("m.login.sso"))
    }

    /// A request limit below tuwunel's minimum is refused with its reason before the start takes a slot or does
    /// anything else: the start reports no step to its observer and the pool lends no slot.
    @Test func uploadLimitBelowTenMebibytesIsRefusedBeforeStart() async {
        // Arrange
        let variant = InstanceVariant(suite: "variants", media: .uploadLimit(bytes: 64 * 1024))
        let pool = HarnessPool(environment: .current)
        let steps = StepLog()

        // Act
        let failure = await #expect(throws: HarnessFailure.self) {
            try await TuwunelInstance.start(variant, using: nil, pool: pool, environment: .current, phases: steps.observer)
        }
        let heldSlots = await pool.heldSlots

        // Assert
        #expect(failure == .invalidVariant(reason: "tuwunel needs max_request_size of at least 10485760 bytes, got 65536"))
        #expect(steps.count == 0)
        #expect(heldSlots == 0)
    }

    /// The template key distinguishes the two things a fresh database depends on.
    @Test func templateKeyDependsOnServerNameAndAdminRoomOnly() {
        // Arrange
        let plain = InstanceVariant()
        let sameDatabase = InstanceVariant(listening: .reserved, tokens: .shortLived(access: .seconds(5), refresh: .seconds(5), grace: .seconds(1), expiredRefresh: .hardLogout))
        let otherServer = InstanceVariant(serverName: "other.test:8448")
        let noAdmin = InstanceVariant(adminRoom: .absent)

        // Act
        let keys = [plain, sameDatabase, otherServer, noAdmin].map(\.templateKey)

        // Assert
        #expect(keys == ["fabric.test-admin", "fabric.test-admin", "other.test_8448-admin", "fabric.test-noadmin"])
    }
}

/// The optional fields of a server configuration, one case of `serverStartsUnderEveryOptionalVariantField` each.
enum OptionalField: String, CaseIterable, Sendable, CustomTestStringConvertible {
    /// Short-lived access and refresh tokens.
    case shortLivedTokens
    /// A TURN server.
    case turn
    /// A 10 MiB request limit.
    case uploadLimit
    /// Rate-limited media creation, which no tenant may share.
    case mediaCreateRateLimit
    /// URL previews of local fixtures.
    case previews
    /// Bundled edits and references.
    case bundling
    /// Native OAuth on a reserved port.
    case nativeOAuth
    /// Another server name without an admin room.
    case otherNameWithoutAdminRoom

    /// The test case's name.
    var testDescription: String { rawValue }

    /// The configuration that sets the field.
    var configuration: ServerConfiguration {
        switch self {
        case .shortLivedTokens:
            ServerConfiguration(tokens: .shortLived(access: .seconds(30), refresh: .seconds(600), grace: .seconds(0), expiredRefresh: .softLogout))
        case .turn: ServerConfiguration(turn: .configured(ttl: .seconds(60)))
        case .uploadLimit: ServerConfiguration(media: .uploadLimit(bytes: 10 * 1024 * 1024))
        case .mediaCreateRateLimit: ServerConfiguration(media: .createRateLimited)
        case .previews: ServerConfiguration(previews: .localFixtures)
        case .bundling: ServerConfiguration(bundling: .editsAndReferences)
        case .nativeOAuth: ServerConfiguration(listening: .reserved, oauth: .native)
        case .otherNameWithoutAdminRoom: ServerConfiguration(serverName: "other.test", adminRoom: .absent)
        }
    }
}

/// A start observer that counts the steps a start reported.
final class StepLog: Sendable {
    /// The steps so far.
    private let reported = Mutex(0)

    /// The observer to hand the start.
    var observer: StartPhaseObserver {
        StartPhaseObserver { [self] _ in reported.withLock { $0 += 1 } }
    }

    /// How many steps the start reported.
    var count: Int {
        reported.withLock { $0 }
    }
}
