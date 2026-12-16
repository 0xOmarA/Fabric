import FabricAccount
import FabricAPI
import FabricCore
@testable import FabricHostKit
import FabricNet
import FabricNotify
import FabricRuntime
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestStore
import Foundation
import Testing

/// `--homeserver` and `--homeserver-of` (agent access 7.8's two servers, W12.7h's part): `--homeserver` sends every
/// account's requests to one URL; with `--homeserver-of name=URL,...` too, an account whose user ID names one of those
/// servers goes to its URL and every other account, registered or not, to `--homeserver`'s.
@Suite(.scratchDirectory)
struct HostHomeserverOptionTests {
    /// The choice an agent host with `extra` parses, or why it is refused.
    private static func choice(_ extra: [String]) throws -> Result<HomeserverChoice, HostOptionError> {
        let root = try TestScratch.newFolder(named: "homeserver").path(percentEncoded: false)
        do {
            return .success(try HostOptions.parse(["--host-role", "agent", "--root", root] + extra).homeserver)
        } catch {
            return .failure(error)
        }
    }

    /// Each account goes to the URL of its user's server, and an account of another server or none registered to the
    /// fallback.
    @Test func eachAccountReachesItsServersListener() async throws {
        // Arrange
        let fallback = "http://127.0.0.1:4001"
        let second = "http://127.0.0.1:4002"
        let choice = try Self.choice(["--homeserver", fallback, "--homeserver-of", "second.fabric.test=\(second)"]).get()
        let paths = FabricPaths(root: try TestScratch.newFolder(named: "endpoints"))
        let registry = try await AccountRegistry.open(paths, writer: .app, profile: .host, signals: LocalOnlySignals())
        let alice = try await Self.register(registry, key: "0123456789abcdef0123456789abcdef", user: "@alice:fabric.test")
        let alice2 = try await Self.register(registry, key: "fedcba9876543210fedcba9876543210", user: "@alice2:second.fabric.test")
        let endpoints = HostEndpoints(registry: registry, choice: choice)

        // Act
        let lookups = [
            await endpoints.homeserver(of: alice), await endpoints.homeserver(of: alice2),
            await endpoints.homeserver(of: try AccountKey("00000000000000000000000000000000")),
        ]

        // Assert
        #expect(
            lookups == [
                .found(try HomeserverURL(validating: fallback)), .found(try HomeserverURL(validating: second)),
                .found(try HomeserverURL(validating: fallback)),
            ])
    }

    /// `--homeserver-of` without `--homeserver`, an entry with no name, no URL or a URL that is none, and a server named
    /// twice are refused; neither option is `perAccount`.
    @Test func malformedServerListsAreRefused() throws {
        // Arrange
        let fallback = ["--homeserver", "http://127.0.0.1:4001"]
        let cases: [[String]] = [
            ["--homeserver-of", "a.test=http://127.0.0.1:4002"], fallback + ["--homeserver-of", "=http://127.0.0.1:4002"],
            fallback + ["--homeserver-of", "a.test"], fallback + ["--homeserver-of", "a.test=not a url"],
            fallback + ["--homeserver-of", "a.test=http://127.0.0.1:4002,a.test=http://127.0.0.1:4003"], [],
        ]

        // Act
        let outcomes = try cases.map { arguments throws in try Self.choice(arguments) }

        // Assert
        #expect(
            outcomes == [
                .failure(.missing("--homeserver")), .failure(.malformed("--homeserver-of", "=http://127.0.0.1:4002")),
                .failure(.malformed("--homeserver-of", "a.test")), .failure(.malformed("--homeserver-of", "a.test=not a url")),
                .failure(.malformed("--homeserver-of", "a.test=http://127.0.0.1:4002,a.test=http://127.0.0.1:4003")), .success(.perAccount),
            ])
    }

    /// Registers an active account `key` of `user`.
    private static func register(_ registry: AccountRegistry, key: String, user: String) async throws -> AccountKey {
        let account = try AccountKey(key)
        let created = try await registry.create(
            NewRegistration(
                key: account, userId: try UserId(user), deviceId: try DeviceId("ENDPOINTS"), homeserver: try HomeserverURL(validating: "https://row.invalid")))
        guard case .applied(let creating) = try await registry.transition(account, from: created.sequence, to: .creating(.creatingStore)) else {
            throw HostHomeserverOptionFailure.notActivated
        }
        _ = try await registry.transition(account, from: creating.sequence, to: .active)
        return account
    }
}

/// Why the test's registry refused an account.
private enum HostHomeserverOptionFailure: Error {
    /// The row did not move to `creating`.
    case notActivated
}
