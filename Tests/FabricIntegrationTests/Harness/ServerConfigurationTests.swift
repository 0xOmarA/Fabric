import FabricCore
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

@testable import FabricTestHarness

/// Self-tests of what makes a tuwunel server shareable (ES 1.13.1): the configuration keys a shared server runs with,
/// the configuration as the farm's key, which configurations are refused, the tenants' names, the template's lock and
/// where the machine's cache keeps templates. None starts a server.
@Suite(.scratchDirectory) struct ServerConfigurationTests {
    /// Every server runs with the keys that keep tenants of one server apart: the OAuth throttle off, the rendezvous
    /// throttle out of reach, presence and typing that never expire on their own, login and OpenID tokens that outlive
    /// the process, and the refresh reuse grace written explicitly as a day.
    @Test func plainConfigurationRendersTheKeysThatMakeItShareable() throws {
        let directory = try TestScratch.newFolder(named: "shared-keys")
        let configuration = TuwunelConfiguration(configuration: ServerConfiguration(), directory: directory, port: nil, registrationToken: "t")

        let lines = try configuration.rendered().split(separator: "\n").map(String.init)

        let expected = [
            "address = [\"127.0.0.1\"]", "allow_federation = false", "trusted_servers = []",
            "oidc_rc_per_second = 0", "oidc_rc_burst_count = 0", "rendezvous_rc_per_second = 1000000",
            "rendezvous_rc_burst_count = 1000000", "presence_idle_timeout_s = 31536000", "presence_offline_timeout_s = 31536000",
            "typing_client_timeout_min_s = 31536000", "typing_client_timeout_max_s = 31536000", "login_token_ttl = 31536000000",
            "openid_token_ttl = 31536000", "refresh_token_reuse_grace = 86400",
        ]
        #expect(expected.filter { !lines.contains($0) } == [])
        #expect(lines.contains { $0.hasPrefix("media_rc_create") } == false)
    }

    @Test func synapseBindsOnlyToLoopbackAndDisablesExternalServices() throws {
        let configuration = SynapseConfiguration(
            options: SynapseOptions(), directory: try TestScratch.newFolder(named: "isolated"),
            port: 8008, baseURL: try #require(URL(string: "http://127.0.0.1:8008")), sharedSecret: "local")
        let document = try JSONSerialization.jsonObject(with: Data(configuration.rendered().utf8))
        let settings = try #require(document as? [String: Any])
        let listeners = try #require(settings["listeners"] as? [[String: Any]])
        #expect(listeners.count == 1)
        #expect(listeners.first?["bind_addresses"] as? [String] == ["127.0.0.1"])
        #expect(settings["federation_domain_whitelist"] as? [String] == [])
        #expect(settings["trusted_key_servers"] as? [String] == [])
        #expect(settings["report_stats"] as? Bool == false)
        #expect(settings["url_preview_enabled"] as? Bool == false)
    }

    /// A token policy writes its own reuse grace and the default one is not written as well, so the key appears exactly
    /// once (tuwunel refuses a configuration that repeats a key).
    @Test func tokenPolicyReuseGraceReplacesTheDefaultOne() throws {
        let directory = try TestScratch.newFolder(named: "policy-grace")
        let policy = TokenPolicy.shortLived(access: .seconds(30), refresh: .seconds(600), grace: .seconds(0), expiredRefresh: .softLogout)
        let configuration = TuwunelConfiguration(
            configuration: ServerConfiguration(tokens: policy), directory: directory, port: nil, registrationToken: "t")

        let lines = try configuration.rendered().split(separator: "\n").map(String.init)

        #expect(lines.filter { $0.hasPrefix("refresh_token_reuse_grace") } == ["refresh_token_reuse_grace = 1"])
    }

    /// The configuration is the farm's key: two variants that differ only in their run folder have equal, equally
    /// hashed configurations, and a variant that differs in a field does not.
    @Test func variantsDifferingOnlyInTheirSuiteShareOneConfiguration() {
        let settings = ServerConfiguration(guests: .allowed)
        let first = InstanceVariant(suite: "first", configuration: settings)
        let second = InstanceVariant(suite: "second", configuration: settings)
        let other = InstanceVariant(suite: "first", configuration: .init(guests: .allowedWithOperator))

        let keys: Set<ServerConfiguration> = [first.configuration, second.configuration, other.configuration]

        #expect(first.configuration == second.configuration)
        #expect(keys.count == 2)
        #expect(first.configuration.guests == .allowed)
        #expect(other.configuration.guests == .allowedWithOperator)
    }

    /// A real media rate limit and a prebuilt database are exclusive; every other field leaves a configuration
    /// shareable.
    @Test func rateLimitedAndPrebuiltConfigurationsAreExclusive() throws {
        let prebuilt = try TestScratch.newFolder(named: "prebuilt")
        let configurations = [
            ServerConfiguration(media: .createRateLimited), ServerConfiguration(database: .prebuilt(prebuilt)),
            ServerConfiguration(guests: .allowedWithOperator, tokenlessReads: .allowed), ServerConfiguration(media: .uploadLimit(bytes: 10_485_760)),
        ]

        let sharing = configurations.map(\.sharing)

        #expect(sharing == [.exclusive(.realRateLimit), .exclusive(.prebuiltAccounts), .shared, .shared])
    }

    /// The farm refuses an exclusive configuration with its reason and launches nothing for it.
    @Test func farmRefusesAnExclusiveConfigurationWithoutLaunching() async {
        let configuration = ServerConfiguration(serverName: "refused.test", media: .createRateLimited)

        let failure = await #expect(throws: HarnessFailure.self) { try await ServerFarm.shared.tenant(configuration) }
        let launches = await ServerFarm.shared.launches(of: configuration)

        #expect(failure == .unshareable(.realRateLimit))
        #expect(launches == 0)
    }

    /// The tag is the FNV-1a hash of the test's ID in 8 lowercase hex digits, zero-padded, followed by the ordinal
    /// (reference vectors: "foobar" hashes to bf9cf968, "akd" to 0d368b73).
    @Test func tenantTagIsTheTestHashFollowedByTheOrdinal() {
        let tests = ["foobar", "akd", "foobar"]
        let ordinals = [3, 1, 12]

        let tags = zip(tests, ordinals).map { TenantNaming(test: $0, ordinal: $1).tag }

        #expect(tags == ["bf9cf9683", "0d368b731", "bf9cf96812"])
    }

    /// A localpart is the prefix in lowercase with every character outside the user ID grammar replaced, then the tag
    /// and the user's number, and it passes the strict user ID grammar; a name is the base and the tag.
    @Test func localpartsAndNamesCarryTheTag() throws {
        let naming = TenantNaming(test: "foobar", ordinal: 3)

        let localpart = naming.localpart(prefix: "Alice Smith!", number: 2)
        let name = naming.name("Lobby")

        #expect(localpart == "alice_smith_-bf9cf9683-2")
        #expect(try UserId(strict: "@\(localpart):fabric.test").rawValue == "@alice_smith_-bf9cf9683-2:fabric.test")
        #expect(name == "Lobby-bf9cf9683")
    }

    /// A run-folder lock is exclusive: while it is held, another open of its file cannot take even a shared lock (a
    /// shared lock would let a second process build the same template at once), and once it is released it can.
    @Test func runFolderLockRefusesEvenASharedLockUntilReleased() async throws {
        let file = try TestScratch.newFolder(named: "lock").appending(path: "template.lock")
        let lock = try await RunFolderLock.acquire(file)
        let other = try FileHandle(forUpdating: file)
        defer { try? other.close() }

        let whileHeld = flock(other.fileDescriptor, LOCK_SH | LOCK_NB)
        lock.release()
        let afterRelease = flock(other.fileDescriptor, LOCK_SH | LOCK_NB)

        #expect(whileHeld == -1)
        #expect(afterRelease == 0)
    }

    /// A template whose operator manifest exists in the machine's cache is reused as it is: no server is started (the
    /// environment's tuwunel is a file that cannot run, so a build would fail), and the template names the manifest's
    /// operator.
    @Test func finishedTemplateIsReusedWithoutABuild() async throws {
        let environment = try Self.cacheEnvironment(binary: "tuwunel 1")
        let folder = try TemplateStore.folder(for: ServerConfiguration(), environment: environment)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let account = TestAccount(userID: try UserId("@operator:fabric.test"), deviceID: try DeviceId("OPERATOR"), accessToken: "token", password: "pw")
        try TemplateManifest.write(account, into: folder)

        let template = try await TemplateStore().template(for: ServerConfiguration(), environment: environment)

        #expect(template.operatorAccount == account)
        #expect(template.database.path(percentEncoded: false) == folder.appending(path: "db", directoryHint: .isDirectory).path(percentEncoded: false))
    }

    /// A template folder without a manifest is what a builder killed halfway left: it is removed before the build
    /// starts again (here the build then fails, as the environment's tuwunel cannot run).
    @Test func partialTemplateIsDiscardedBeforeItIsBuiltAgain() async throws {
        let environment = try Self.cacheEnvironment(binary: "tuwunel 1")
        let folder = try TemplateStore.folder(for: ServerConfiguration(), environment: environment)
        try FileManager.default.createDirectory(at: folder.appending(path: "db"), withIntermediateDirectories: true)
        let leftover = folder.appending(path: "db/half-written")
        try Data("x".utf8).write(to: leftover)

        let failure = await #expect(throws: HarnessFailure.self) {
            try await TemplateStore().template(for: ServerConfiguration(), environment: environment)
        }

        #expect(failure == .toolMissing(name: "tuwunel", path: environment.tuwunel.path()))
        #expect(FileManager.default.fileExists(atPath: leftover.path(percentEncoded: false)) == false)
    }

    /// A cached template is named by the tuwunel binary it was built with: the same binary names the same folder in
    /// the cache's `server-templates`, starting with the template key, and the binary rewritten in place (another
    /// tuwunel under the same path) names another one, so no run clones a database another tuwunel made.
    @Test func cachedTemplateFolderFollowsTheTuwunelBinary() throws {
        let environment = try Self.cacheEnvironment(binary: "tuwunel 1")
        let before = try TemplateStore.folder(for: ServerConfiguration(), environment: environment)
        let again = try TemplateStore.folder(for: ServerConfiguration(), environment: environment)

        try Data("tuwunel 2, a longer build".utf8).write(to: environment.tuwunel)
        let after = try TemplateStore.folder(for: ServerConfiguration(), environment: environment)

        #expect(again == before)
        #expect(after != before)
        #expect(before.deletingLastPathComponent().path(percentEncoded: false) == environment.cacheDirectory.appending(path: "server-templates/").path(percentEncoded: false))
        #expect(before.lastPathComponent.hasPrefix("fabric.test-admin-"))
        #expect(after.lastPathComponent.hasPrefix("fabric.test-admin-"))
    }

    /// Configurations whose fresh databases are the same share one cached template whatever else they set, and one
    /// without the admin room or of another server name has its own.
    @Test func cachedTemplateIsSharedOnlyByConfigurationsOfOneDatabase() throws {
        let environment = try Self.cacheEnvironment(binary: "tuwunel 1")
        let configurations = [
            ServerConfiguration(), ServerConfiguration(guests: .allowed), ServerConfiguration(adminRoom: .absent),
            ServerConfiguration(serverName: "other.test"),
        ]

        let folders = try configurations.map { try TemplateStore.folder(for: $0, environment: environment) }

        #expect(folders[0] == folders[1])
        #expect(Set(folders).count == 3)
    }

    /// Without a tuwunel binary the template's cache folder cannot be named, which fails as a start would.
    @Test func cachedTemplateOfAMissingTuwunelFailsAsAStartWould() throws {
        let cache = try TestScratch.newFolder(named: "cache")
        let environment = HarnessEnvironment(variables: ["FABRIC_CACHE_DIR": cache.path(percentEncoded: false), "FABRIC_TUWUNEL": "/nonexistent/tuwunel"])

        let failure = #expect(throws: HarnessFailure.self) {
            try TemplateStore.folder(for: ServerConfiguration(), environment: environment)
        }

        #expect(failure == .toolMissing(name: "tuwunel", path: "/nonexistent/tuwunel"))
    }

    /// An environment whose machine cache is a scratch folder and whose tuwunel is a scratch file holding `binary`,
    /// which exists (so the cache can name its templates) but cannot run.
    private static func cacheEnvironment(binary: String) throws -> HarnessEnvironment {
        let folder = try TestScratch.newFolder(named: "machine")
        let tuwunel = folder.appending(path: "tuwunel", directoryHint: .notDirectory)
        try Data(binary.utf8).write(to: tuwunel)
        return HarnessEnvironment(variables: [
            "FABRIC_CACHE_DIR": folder.appending(path: "cache", directoryHint: .isDirectory).path(percentEncoded: false),
            "FABRIC_TUWUNEL": tuwunel.path(percentEncoded: false),
        ])
    }
}
