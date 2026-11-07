import FabricAPI
import FabricCore
@testable import FabricHostKit
import FabricJSON
import FabricTestScratchTesting
import FabricTestServer
import FabricTestTime
import Foundation
import Synchronization
import Testing

/// The proactive refresh across owners (EI 1.10, PN 1.3.5; C57, R2-PERFORMANCE-06) on the in-process `HostRig`: the
/// schedule a first owner commits is honoured by the next one. The rig's server issues 60 s access tokens with refresh
/// tokens (`RigRefreshTokens`): a refresh rotates the device's access token at the model, which revokes the old one,
/// so a request still carrying it is answered 401.
@Suite(.scratchDirectory)
struct TokenRefreshSystemTests {
    /// C57: the user signs in with a refresh token through an app (the `provision` line with `refreshToken`,
    /// `expiresInMilliseconds` 60 000 and the server's `Date` as `issuedAt`) while an agent stands by; the app quits
    /// before the half-life and the agent owns. Until 30 s after the issue no refresh is made; once the clocks pass it,
    /// the agent makes exactly one `/refresh`, at the half-life, no request was answered 401 before it, the
    /// server rotated the device's token, and the new token is not refreshed in the next 25 s, before its own half-life.
    @Test func proactiveRefreshFiresInTheAgentMemberAfterTheHandoverAtHalfLife() async throws {
        try await HostRig.with(named: "c57-refresh") { rig in
            // Arrange
            IdleServer.answer(rig.server)
            let tokens = RigRefreshTokens(model: rig.model, lifetime: .seconds(60))
            tokens.serve(on: rig.server)
            let agent = try await rig.launch(.agent)
            try await rig.time.settle()
            let app = try await rig.launch(.app)
            let user = try rig.model.registerUser("refresh")
            let issued = rig.server.now
            let key = try await tokens.provision(user, issuedAt: issued, through: app)
            _ = try await app.waitForOwning(key)
            try await rig.time.settle()
            _ = try await app.quit()
            _ = try await agent.waitForOwning(key)
            try await rig.time.settle()
            let mark = rig.server.exchanges.count

            // Act
            try await rig.time.advance(by: .seconds(29))
            let refreshesBeforeHalfLife = tokens.refreshes
            try await rig.time.advance(by: .seconds(2))
            let refreshesAtHalfLife = tokens.refreshes
            let onlyTheAgentRan = app.hasRunEnded && !agent.hasRunEnded
            let entries = Array(rig.server.exchanges.dropFirst(mark))
            let refreshIndex = entries.firstIndex { $0.request.path == RigRefreshTokens.path } ?? entries.endIndex
            let unauthorized = entries[..<refreshIndex].filter { $0.status == 401 }.map(\.request.path)
            let refreshedAt = entries.first { $0.request.path == RigRefreshTokens.path }.map { rig.server.epoch.advanced(by: $0.arrivedAt.offset) }
            let renewed = try #require(rig.model.current(user))
            try await rig.time.advance(by: .seconds(25))
            let refreshesBeforeTheNextHalfLife = tokens.refreshes

            // Assert
            #expect(refreshesBeforeHalfLife == 0)
            #expect(unauthorized.isEmpty)
            #expect(refreshesAtHalfLife == 1)
            #expect(onlyTheAgentRan)
            #expect(refreshesBeforeTheNextHalfLife == 1)
            #expect(entries.filter { $0.request.path == RigRefreshTokens.path }.count == 1)
            #expect(refreshedAt.map { issued.duration(to: $0) } == .seconds(30))
            #expect(renewed.accessToken != user.accessToken)
        }
    }
}

/// Refresh tokens at the rig's server (`POST /refresh`, spec `client-server-api` "Refreshing access tokens"): the
/// first token pair is the test's, handed to a member through `provision`; each refresh with the current refresh token
/// rotates the device's access token at the model (`ServerModel.signInAgain`) and answers the new pair with the same
/// lifetime. The model serves no `/login`, so the first pair is never asked for.
final class RigRefreshTokens: Sendable {
    /// The refresh endpoint.
    static let path = "/_matrix/client/v3/refresh"

    /// The model whose devices the tokens act as.
    private let model: ServerModel
    /// The lifetime every issued access token states.
    private let lifetime: Duration
    /// The device of the current refresh token, the token's number and the refreshes answered.
    private let state = Mutex(RefreshLedger())

    /// Tokens of `model`'s devices that live for `lifetime`.
    init(model: ServerModel, lifetime: Duration) {
        self.model = model
        self.lifetime = lifetime
    }

    /// How many refreshes the server answered.
    var refreshes: Int {
        state.withLock { $0.refreshes }
    }

    /// Adds the refresh route to `server`.
    func serve(on server: MemoryHomeserver) {
        server.addRoute(
            MemoryRoute("rig.refresh", serving: RequestPattern(.post, Self.path)) { [self] request, _ in
                guard case .parsed(let document) = request.body.json, let presented = try? document.root.decode(String.self, at: "refresh_token"),
                    let device = state.withLock({ $0.device(refreshedBy: presented) }), let renewed = try? model.signInAgain(device)
                else {
                    return .answer(.response(.matrixError(status: 401, errcode: "M_UNKNOWN_TOKEN", message: "Unknown refresh token")))
                }
                let refresh = state.withLock { $0.refreshed(renewed) }
                return .answer(.response(.ok(answer(of: renewed, refresh: refresh))))
            })
    }

    /// Signs `user` in through `host` with the first refresh token, issued at `issuedAt`; returns the account.
    func provision(_ user: ModelAccount, issuedAt: ServerInstant, through host: RigHost) async throws -> AccountKey {
        let refresh = state.withLock { $0.signedIn(user) }
        let result = try await host.command(
            "provision",
            [
                "user": .string(user.userId.rawValue), "device": .string(user.deviceId.rawValue),
                "accessToken": .string(user.accessToken.revealForAuthorizationHeader()), "homeserver": .string(HostRig.homeserver),
                "refreshToken": .string(refresh), "expiresInMilliseconds": .number(JSONNumber(lifetimeMilliseconds)),
                "issuedAt": .string(HTTPDateText.format(issuedAt)),
            ])
        return try result.decode(AccountKey.self, at: "account")
    }

    /// The lifetime in whole milliseconds.
    private var lifetimeMilliseconds: Int64 {
        Int64(clamping: lifetime.components.seconds * 1_000 + lifetime.components.attoseconds / 1_000_000_000_000_000)
    }

    /// The answer of a refresh.
    private func answer(of device: ModelAccount, refresh: String) -> JSONValue {
        [
            "access_token": .string(device.accessToken.revealForAuthorizationHeader()), "refresh_token": .string(refresh),
            "expires_in_ms": .number(JSONNumber(lifetimeMilliseconds)),
        ]
    }
}

/// What `RigRefreshTokens` handed out.
private struct RefreshLedger: Sendable {
    /// The device the current refresh token renews.
    var device: ModelAccount?
    /// The current refresh token.
    var current: String?
    /// The number of the last refresh token issued.
    var issued = 0
    /// The refreshes answered.
    var refreshes = 0

    /// The first refresh token of `device`.
    mutating func signedIn(_ device: ModelAccount) -> String {
        self.device = device
        return next()
    }

    /// The device `presented` renews, when it is the current refresh token.
    func device(refreshedBy presented: String) -> ModelAccount? {
        presented == current ? device : nil
    }

    /// The next refresh token of `renewed`, counting the refresh.
    mutating func refreshed(_ renewed: ModelAccount) -> String {
        device = renewed
        refreshes += 1
        return next()
    }

    /// A new refresh token, which replaces the current one.
    private mutating func next() -> String {
        issued += 1
        let token = "rig-refresh-\(issued)"
        current = token
        return token
    }
}

extension ServerExchange {
    /// The answer's status, absent while the exchange has none.
    var status: Int? {
        if case .answered(let status, _) = disposition {
            return status
        }
        return nil
    }
}
