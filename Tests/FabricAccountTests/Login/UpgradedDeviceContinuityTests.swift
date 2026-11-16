import FabricAPI
import FabricAccount
import FabricCore
import FabricJSON
import FabricProtocol
import FabricTestTime
import Foundation
import Testing

/// The continuity check of a guest's upgraded device (EI 1.36 step 4; audit once-and-order-5, G-1), which the attempt
/// and the recovery at launch both run with nobody necessarily watching: the device is the guest's own, so a check that
/// fails for a reason that can pass is tried a few times on the app's growing pause and, if it still cannot be made, ends
/// as unchecked with nothing logged out. Weaker oracle: the answers are scripted; `GuestUpgradeInPlaceRuntimeTests`
/// runs the upgrade through the runtime.
struct UpgradedDeviceContinuityTests {
    /// The failures a check meets that can pass: a 502, no connection, a timeout, the server's limit.
    static let passingFailures: [NetworkFailure] = [
        .serverUnavailable(status: 502), .connectivity(.noPath), .outcomeUnknown(.timedOutAfterSend), .rateLimited(retryAfter: .seconds(1)),
    ]

    /// The check fails once for each kind of reason that can pass: it goes again after the growing pause (none for the
    /// limit, whose wait the coordinator holds) and finds the device intact; nothing is logged out.
    @Test(arguments: passingFailures)
    func aCheckThatFailsOnceGoesAgainAndFindsTheDevice(failure: NetworkFailure) async throws {
        // Arrange
        let sender = ScriptedSender()
        sender.script(.queryKeys, .failure(failure))
        sender.script(.queryKeys, .value(try Self.keys()))
        let pauses = ManualTimeSource()
        let flows = Self.flows(sender, pauses)
        let expected: [Duration] = if case .rateLimited = failure { [] } else { [.seconds(2)] }

        // Act
        let (continuity, waited) = await Self.driving(pauses, through: expected.count) {
            await flows.upgradedDeviceContinues(try! Self.session(), device: try! DeviceId("GUESTDEVICE"), keys: Self.identityKeys)
        }

        // Assert
        #expect(continuity == .intact)
        #expect(waited == expected)
        #expect(sender.requests(.queryKeys).count == 2)
        #expect(sender.sessionEndings.isEmpty)
    }

    /// The check keeps failing with 502: it is sent five times (pauses 2, 4, 8 and 16 s) and ends unchecked; the guest's
    /// device is not logged out.
    @Test func aCheckThatKeepsFailingEndsUncheckedAndLogsNothingOut() async throws {
        // Arrange
        let sender = ScriptedSender()
        sender.script(.queryKeys, .failure(.serverUnavailable(status: 502)), times: 8)
        sender.script(.logout, .value(JSONObject()))
        let pauses = ManualTimeSource()
        let flows = Self.flows(sender, pauses)

        // Act
        let (continuity, waited) = await Self.driving(pauses, through: 4) {
            await flows.upgradedDeviceContinues(try! Self.session(), device: try! DeviceId("GUESTDEVICE"), keys: Self.identityKeys)
        }

        // Assert
        #expect(continuity == .unchecked)
        #expect(waited == [.seconds(2), .seconds(4), .seconds(8), .seconds(16)])
        #expect(sender.requests(.queryKeys).count == 5)
        #expect(sender.sessionEndings.isEmpty)
    }

    /// A refused check (403) is final: it ends unchecked at once, and nothing is logged out.
    @Test func aRefusedCheckEndsUncheckedAndLogsNothingOut() async throws {
        // Arrange
        let sender = ScriptedSender()
        sender.script(.queryKeys, .failure(.rejected(.forbidden, status: 403)))
        sender.script(.logout, .value(JSONObject()))
        let pauses = ManualTimeSource()
        let flows = Self.flows(sender, pauses)

        // Act
        let (continuity, waited) = await Self.driving(pauses, through: 0) {
            await flows.upgradedDeviceContinues(try! Self.session(), device: try! DeviceId("GUESTDEVICE"), keys: Self.identityKeys)
        }

        // Assert
        #expect(continuity == .unchecked)
        #expect(waited.isEmpty)
        #expect(sender.sessionEndings.isEmpty)
    }

    // MARK: Helpers

    /// The guest's identity keys.
    private static let identityKeys = DeviceIdentityKeys(ed25519: "ed-key", curve25519: "curve-key")

    /// The upgraded session of the guest's own device.
    private static func session() throws -> SignedInSession {
        SignedInSession(
            homeserver: try HomeserverURL(validating: "https://example.org"), userId: try UserId("@guest:example.org"),
            deviceId: try DeviceId("GUESTDEVICE"), api: .legacy,
            tokens: IssuedTokens(access: AccessToken("upgraded"), refresh: .notIssued, lifetime: .unstated, issuedAt: .unknown(.notReportedByServer)),
            signIn: .password)
    }

    /// The executor over `sender`, pausing exactly (no jitter) on `pauses`.
    private static func flows(_ sender: ScriptedSender, _ pauses: ManualTimeSource) -> SignInFlows {
        SignInFlows(
            sender: sender, authenticator: RefusingBrowser(), channel: .tests, estimate: ServerClockEstimate(time: pauses.timeSource),
            time: pauses.timeSource, jitter: .none)
    }

    /// A `/keys/query` answer listing the guest's device with its keys.
    private static func keys() throws -> QueryKeysResponse {
        let user = try UserId("@guest:example.org")
        let object = DeviceKeysObject(
            userId: user, deviceId: try DeviceId("GUESTDEVICE"), algorithms: [],
            keys: KeyMap(entries: [
                KeyMapEntry(id: KeyID(algorithm: .ed25519, identifier: "GUESTDEVICE"), value: "ed-key"),
                KeyMapEntry(id: KeyID(algorithm: .curve25519, identifier: "GUESTDEVICE"), value: "curve-key"),
            ]),
            signatures: Signatures(signers: []))
        return QueryKeysResponse(deviceKeys: JSONMap([JSONKey(user.rawValue): JSONMap([JSONKey("GUESTDEVICE"): object])]))
    }

    /// Runs `body` while a driver moves `pauses` through `count` sleeps of the executor, each to its deadline; a sleep after
    /// them is an issue and cancels `body`. The driver is cancelled when `body` ends, so no pause leaves the test waiting.
    private static func driving(
        _ pauses: ManualTimeSource, through count: Int, _ body: @escaping @Sendable () async -> UpgradeContinuity
    ) async -> (UpgradeContinuity, [Duration]) {
        let work = Task { await body() }
        let driver = Task { () async -> [Duration] in
            var waited: [Duration] = []
            for _ in 0..<count {
                guard await pauses.continuous.sleepers(atLeast: 1) == .reached, let next = pauses.continuous.nextDeadline else {
                    return waited
                }
                waited.append(next.after)
                await pauses.advance(by: next.after)
            }
            if await pauses.continuous.sleepers(atLeast: 1) == .reached {
                Issue.record("the check slept again after the \(count) pauses expected")
                work.cancel()
            }
            return waited
        }
        let value = await work.value
        driver.cancel()
        return (value, await driver.value)
    }
}

/// A browser no check opens.
private struct RefusingBrowser: WebAuthenticator {
    /// Refuses.
    func authenticate(_ request: WebAuthRequest) async throws(WebAuthFailure) -> WebAuthResult {
        throw .presentationUnavailable
    }
}
