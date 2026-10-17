import Foundation
import Testing

import FabricCore
import FabricJSON
import FabricTestHarness

/// Tests that tuwunel accepts the configuration each variant field produces and behaves as the field says.
struct InstanceVariantTests {
    /// The server answers `/versions` under every optional field, so a mistyped key or value would show here
    /// as a server that refuses its configuration.
    @Test func serverStartsUnderEveryOptionalVariantField() async throws {
        // Arrange
        let variants: [InstanceVariant] = [
            InstanceVariant(suite: "variants", tokens: .shortLived(access: .seconds(30), refresh: .seconds(600), grace: .seconds(0), expiredRefresh: .softLogout)),
            InstanceVariant(suite: "variants", turn: .configured(ttl: .seconds(60))),
            InstanceVariant(suite: "variants", media: .uploadLimit(bytes: 10 * 1024 * 1024)),
            InstanceVariant(suite: "variants", media: .createRateLimited),
            InstanceVariant(suite: "variants", previews: .localFixtures),
            InstanceVariant(suite: "variants", bundling: .editsAndReferences),
            InstanceVariant(suite: "variants", listening: .reserved, oauth: .native),
            InstanceVariant(suite: "variants", serverName: "other.test", adminRoom: .absent),
        ]

        // Act
        var statuses: [Int] = []
        for variant in variants {
            let status = try await TuwunelInstance.withInstance(variant) { instance in
                try await instance.request(RawAdminRequest(method: .get, path: "/_matrix/client/versions"), as: nil).status
            }
            statuses.append(status)
        }

        // Assert
        #expect(statuses == Array(repeating: 200, count: variants.count))
    }

    /// Short-lived tokens reach the server: the login response advertises the access token's lifetime.
    @Test func shortLivedTokenVariantMakesLoginReturnAnExpiry() async throws {
        let variant = InstanceVariant(
            suite: "variants",
            tokens: .shortLived(access: .seconds(30), refresh: .seconds(600), grace: .seconds(0), expiredRefresh: .softLogout))
        try await TuwunelInstance.withInstance(variant) { instance in
            // Arrange
            let account = try await instance.registerUser(prefix: "tokens")

            // Act
            let login = try await instance.request(
                RawAdminRequest(
                    method: .post, path: "/_matrix/client/v3/login",
                    body: [
                        "type": "m.login.password", "identifier": ["type": "m.id.user", "user": .string(account.userID.rawValue)],
                        "password": .string(account.password), "refresh_token": true,
                    ]),
                as: nil)

            // Assert
            let root = try login.document().root
            #expect(login.status == 200)
            #expect(try root.decode(Int64.self, at: "expires_in_ms") <= 30_000)
            #expect(try root.decode(String.self, at: "refresh_token").isEmpty == false)
        }
    }

    /// A server with a 10 MiB request limit accepts a small upload and refuses one of 20 MiB, either with 413 or
    /// by resetting the connection while the body is still being sent. It asks the server itself (`serverURL`), not
    /// the fault-matrix sweep's proxy, which would answer a reset upstream with a 500.
    @Test func uploadLimitVariantRefusesLargeUploads() async throws {
        try await TuwunelInstance.withInstance(InstanceVariant(suite: "variants", media: .uploadLimit(bytes: 10 * 1024 * 1024))) { instance in
            // Arrange
            let account = try await instance.registerUser(prefix: "upload")
            let http = HarnessHTTP(baseURL: instance.serverURL, timeout: .seconds(5))
            func upload(bytes: Int) async throws -> Int {
                try await http.send(
                    RawAdminRequest(
                        method: .post, path: "/_matrix/media/v3/upload",
                        upload: .init(data: Data(count: bytes), contentType: "application/octet-stream")),
                    bearer: account.accessToken
                ).status
            }

            // Act
            let small = try await upload(bytes: 1024)
            let large = try? await upload(bytes: 20 * 1024 * 1024)

            // Assert
            #expect(small == 200)
            #expect(large == nil || large == 413, "a refused upload ends as a reset connection or a 413, got \(String(describing: large))")
        }
    }

    /// A legacy SSO instance starts with another instance as its identity provider and answers the login flows
    /// with an SSO flow.
    @Test func ssoVariantStartsAgainstAnUpstreamNativeOAuthInstance() async throws {
        let upstreamVariant = InstanceVariant(suite: "variants-upstream", listening: .reserved, oauth: .native)
        try await TuwunelInstance.withInstance(upstreamVariant) { upstream in
            // Arrange
            let downstreamVariant = InstanceVariant(suite: "variants", sso: .upstream(issuer: upstream.baseURL))

            // Act
            let flows = try await TuwunelInstance.withInstance(downstreamVariant) { downstream in
                try await downstream.request(RawAdminRequest(method: .get, path: "/_matrix/client/v3/login"), as: nil)
            }

            // Assert
            #expect(flows.status == 200)
            #expect(flows.text.contains("m.login.sso"))
        }
    }

    /// A request limit below tuwunel's minimum is refused with its reason before any process starts.
    @Test func uploadLimitBelowTenMebibytesIsRefusedBeforeStart() async {
        // Arrange
        let variant = InstanceVariant(suite: "variants", media: .uploadLimit(bytes: 64 * 1024))

        // Act
        let failure = await #expect(throws: HarnessFailure.self) { try await TuwunelInstance.start(variant) }

        // Assert
        #expect(failure == .invalidVariant(reason: "tuwunel needs max_request_size of at least 10485760 bytes, got 65536"))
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
