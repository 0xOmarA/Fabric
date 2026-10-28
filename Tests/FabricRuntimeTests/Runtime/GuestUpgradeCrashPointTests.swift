import FabricAPI
import FabricAccount
import FabricCore
import FabricRuntime
import FabricStore
import FabricTestScratchTesting
import Testing

/// The guest upgrade honours its crash points (EI 1.36, DC 20.3): a `fail` rule at one ends the attempt there with a
/// local fault and runs nothing after it, so the journal is left as a kill at that instant leaves it. Run through the
/// production `ProcessRuntime` owning a guest, against a server that answers the upgrade's first requests. The runtime's
/// recovery at acquisition runs in the guest's queue before or after the attempt; either way it leaves the journal as
/// the attempt left it, since before the attempt there is none and after it the server's later `whoami` finds no path.
@Suite(.serialized, .scratchDirectory)
struct GuestUpgradeCrashPointTests {
    /// `fail` at `guestUpgrade.afterRequested`: the attempt ends `failed` with a local fault, no `/register` is sent,
    /// and the journal keeps `requested`.
    @Test func failAfterTheRequestedCommitSendsNoRegistrationAndKeepsTheJournal() async throws {
        // Arrange
        let rule = CrashScopeRule(name: "guestUpgrade.afterRequested", match: .every, action: .fail)

        // Act
        let run = try await Self.attempt(armed: rule)

        // Assert
        #expect(run.outcome == .failed(.network(.localFault(.unclassifiedTransportOutcome))))
        #expect(run.registrations == 0)
        #expect(run.journal == .found(.requested))
    }

    /// `fail` at `guestUpgrade.afterAnswer`: the refused `/register` was sent, yet the attempt ends `failed` with a
    /// local fault instead of acting on the answer, and the journal keeps `requested` for the recovery.
    @Test func failAfterTheAnswerIgnoresTheAnswerAndKeepsTheJournal() async throws {
        // Arrange
        let rule = CrashScopeRule(name: "guestUpgrade.afterAnswer", match: .every, action: .fail)

        // Act
        let run = try await Self.attempt(armed: rule)

        // Assert
        #expect(run.outcome == .failed(.network(.localFault(.unclassifiedTransportOutcome))))
        #expect(run.registrations == 1)
        #expect(run.journal == .found(.requested))
    }

    /// One upgrade attempt of a guest owned by the unit's runtime, inside a crash scope over the unit's data root that
    /// arms `rule`.
    private static func attempt(armed rule: CrashScopeRule) async throws -> UpgradeRun {
        let unit = try await RuntimeUnit.make(upgrade: .refusing)
        let creation = AccountCreation(stores: AppStoreCreation(environment: unit.environment), recovery: unit.environment.creationRecovery)
        let guest = try await creation.create(for: .guest(try guestSession(), .serverDefault))
        let runtime = try unit.processRuntime()
        let recorder = OwnershipRecorder(runtime.coordinator, account: guest)
        let outcome = await CrashPoints.withRules([rule], world: unit.paths.root) { _ in
            let running = Task { await runtime.run() }
            await recorder.waitForOwning()
            let outcome = await runtime.guestUpgrade(authenticator: AbsentBrowser()).attempt(
                guest, password: Passphrase("chosen-pw"), responder: TokenResponder())
            await runtime.quit(.terminating)
            await running.value
            return outcome
        }
        let readers = try ReaderPool(
            store: StoreLocation(root: unit.paths, account: guest), connections: .forRole(.host), profile: .host,
            sealing: unit.custodian.sealingKey(for: guest))
        let journal = try await readers.read { snapshot throws(StoreFailure) in try GuestUpgradeRecord.read(in: snapshot) }.value
        return UpgradeRun(outcome: outcome, registrations: unit.server.registrations, journal: journal)
    }

    /// The guest's session as `kind=guest` registration issues it; the server's `whoami` names the same user and device.
    private static func guestSession() throws -> GuestSession {
        GuestSession(
            homeserver: try HomeserverURL(validating: "https://silent.invalid"), userId: try UserId("@guest42:fabric.test"),
            deviceId: try DeviceId("GUESTDEV"),
            tokens: IssuedTokens(access: AccessToken("guest-token"), refresh: .notIssued, lifetime: .unstated, issuedAt: .unknown(.notReportedByServer)))
    }
}

/// What one attempt left.
private struct UpgradeRun {
    /// How the attempt ended.
    let outcome: GuestUpgradeOutcome
    /// The `/register` requests the server refused.
    let registrations: Int
    /// The guest's upgrade journal afterwards.
    let journal: GuestUpgradeLookup
}

/// No browser sheet can be presented; the refusing server never asks for one.
private struct AbsentBrowser: WebAuthenticator {
    /// No window can present the sheet.
    func authenticate(_ request: WebAuthRequest) async throws(WebAuthFailure) -> WebAuthResult {
        throw .presentationUnavailable
    }
}

/// Answers a UIA stage with a registration token; the refusing server asks for none.
private struct TokenResponder: UIAResponder {
    /// The answer of `request`.
    func respond(to request: UIAStageRequest) async -> UIAAnswer {
        .registrationToken("unused")
    }
}
