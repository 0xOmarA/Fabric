import FabricAPI
import FabricAccount
import FabricCore
import FabricStore
import FabricTestScratchTesting
import FabricWork
import Testing

/// The hand-off race of EI 1.34 "Account departure" over the real registry: the server's 2xx kills the token, so the
/// engine may never record the success (the owner yields, or the coordinator retires the store on the dead token
/// first). The departure watches the registry through `RegistrySessionWatch`, woken by the registry's own
/// `accountsChanged` on the loopback signals, and enters the production journal when the server destroyed the device
/// after a request that can take effect may have left; a device removed while nothing that can take effect had left is
/// not the departure. Every step is a registry read or write and the runners are driven by the test, so no clock is
/// involved: `RegistryScene` holds one registry and no account store.
@Suite(.scratchDirectory)
struct AccountDepartureHandOffTests {
    /// The runner is still waiting on an intent whose request may be out, its success never recorded, when the
    /// coordinator retires the store on the dead token: the departure enters the journal with the consent and says the
    /// success is unconfirmed, the registry holds the journal's first step, and the stranded runner is cancelled.
    @Test func aRevocationWhileTheRequestMayHaveLeftEntersTheJournalUnconfirmed() async throws {
        // Arrange
        let scene = try await RegistryScene.make()
        let runner = StrandedRunner(interrupted: .mayHaveLeft)
        let departure = scene.departure(runner: runner)

        // Act
        async let outcome = departure.depart(LogoutAllOperation(), consent: scene.consent, responder: CancellingResponder())
        await runner.started()
        _ = try await AccountRetirement(registry: scene.registry).retire(scene.account, reason: .deviceRevoked(.hardLogout))
        let ended = await outcome
        let stage = try await scene.stage()

        // Assert
        #expect(ended == .journalEnteredUnconfirmed(.loggingOut(.stoppingOwners)))
        #expect(stage == .loggingOut(.stoppingOwners))
        #expect(runner.wasCancelled)
    }

    /// Another device or an administrator removes this device while the operation's intent cannot have sent anything
    /// that takes effect (not yet written, parked for the user's answer to the server's challenge, or queued behind
    /// another account operation): the departure enters nothing and reports the session ended elsewhere, the registry
    /// keeps the retirement, and the runner is cancelled, so the user is never told that the account was deactivated
    /// or every session signed out.
    @Test(arguments: [OperationHold.notWritten, .awaitingUser, .queued])
    func aDeviceRemovedWhileTheIntentCouldNotHaveTakenEffectEndsElsewhereWithoutTheJournal(hold: OperationHold)
        async throws
    {
        // Arrange
        let scene = try await RegistryScene.make()
        let runner = StrandedRunner(interrupted: .held(hold))
        let departure = scene.departure(runner: runner)

        // Act
        async let outcome = departure.depart(LogoutAllOperation(), consent: scene.consent, responder: CancellingResponder())
        await runner.started()
        _ = try await AccountRetirement(registry: scene.registry).retire(scene.account, reason: .deviceRevoked(.hardLogout))
        let ended = await outcome
        let stage = try await scene.stage()

        // Assert
        #expect(ended == .sessionEndedElsewhere(.retired(.deviceRevoked(.hardLogout))))
        #expect(stage == .retired(.deviceRevoked(.hardLogout)))
        #expect(runner.wasCancelled)
    }

    /// After a handover the next owner resends the request with the dead token: the coordinator records the server's
    /// revocation and the intent parks `signedOut`. The watch holds its wake-up back, so the runner always ends first and
    /// the departure must read the registry itself after that end: the device destroyed after a possible send is the
    /// departure, unconfirmed, and the departure cancels the watch it no longer needs.
    @Test func aResendParkedSignedOutOnARevokedDeviceEntersTheJournalUnconfirmed() async throws {
        // Arrange
        let scene = try await RegistryScene.make()
        let registry = scene.registry
        let account = scene.account
        let runner = ActingRunner(end: .ended(.parked(.signedOut))) {
            _ = try? await AccountRetirement(registry: registry).retire(account, reason: .deviceRevoked(.hardLogout))
        }
        let watch = HeldBackSessionWatch(registry: registry, signals: scene.signals)
        let departure = scene.departure(runner: runner, session: watch)

        // Act
        let outcome = await departure.depart(
            DeactivateAccountOperation(erasure: .keepContent), consent: scene.consent, responder: CancellingResponder())
        let stage = try await scene.stage()

        // Assert
        #expect(outcome == .journalEnteredUnconfirmed(.loggingOut(.stoppingOwners)))
        #expect(stage == .loggingOut(.stoppingOwners))
        #expect(watch.wasCancelled)
    }

    /// The server refuses the operation for good after the device was removed elsewhere (a refusal answers a request
    /// the server did not carry out; one sent after a success would carry a dead token): with the runner ending first,
    /// the departure enters nothing, reports the session ended elsewhere and leaves the retirement in the registry.
    @Test func aRefusalEndingTheRunAfterTheDeviceWasRemovedEndsElsewhereWithoutTheJournal() async throws {
        // Arrange
        let scene = try await RegistryScene.make()
        let registry = scene.registry
        let account = scene.account
        let runner = ActingRunner(end: .ended(.failed(.rejected(try ErrorCode("M_FORBIDDEN"))))) {
            _ = try? await AccountRetirement(registry: registry).retire(account, reason: .deviceRevoked(.hardLogout))
        }
        let watch = HeldBackSessionWatch(registry: registry, signals: scene.signals)
        let departure = scene.departure(runner: runner, session: watch)

        // Act
        let outcome = await departure.depart(
            DeactivateAccountOperation(erasure: .keepContent), consent: scene.consent, responder: CancellingResponder())
        let stage = try await scene.stage()

        // Assert
        #expect(outcome == .sessionEndedElsewhere(.retired(.deviceRevoked(.hardLogout))))
        #expect(stage == .retired(.deviceRevoked(.hardLogout)))
        #expect(watch.wasCancelled)
    }

    /// A soft logout while the operation runs keeps the device on the server: the intent's `signedOut` park is not a
    /// departure, the journal is not entered, and the registry keeps the soft logout.
    @Test func aSoftLogoutDuringTheRunStaysWithTheRunnersEnd() async throws {
        // Arrange
        let scene = try await RegistryScene.make()
        let registry = scene.registry
        let account = scene.account
        let runner = ActingRunner(end: .ended(.parked(.signedOut))) {
            guard case .found(let row) = try? await registry.account(account) else {
                return
            }
            _ = try? await registry.transition(account, from: row.sequence, to: .softLoggedOut(.serverRequested))
        }
        let departure = scene.departure(runner: runner)

        // Act
        let outcome = await departure.depart(LogoutAllOperation(), consent: scene.consent, responder: CancellingResponder())
        let stage = try await scene.stage()

        // Assert
        #expect(outcome == .stayed(.ended(.parked(.signedOut))))
        #expect(stage == .softLoggedOut(.serverRequested))
    }

    /// A retirement for another reason than the server's (the custody check found a copied store) while the operation
    /// runs ends the wait without entering the journal: the retired-session sheet takes over, the registry keeps that
    /// reason, and the runner is cancelled.
    @Test func aRetirementForACopiedStoreDuringTheRunEndsElsewhereWithItsReason() async throws {
        // Arrange
        let scene = try await RegistryScene.make()
        let runner = StrandedRunner(interrupted: .mayHaveLeft)
        let departure = scene.departure(runner: runner)

        // Act
        async let outcome = departure.depart(LogoutAllOperation(), consent: scene.consent, responder: CancellingResponder())
        await runner.started()
        _ = try await AccountRetirement(registry: scene.registry).retire(scene.account, reason: .copiedFromAnotherMac)
        let ended = await outcome
        let stage = try await scene.stage()

        // Assert
        #expect(ended == .sessionEndedElsewhere(.retired(.copiedFromAnotherMac)))
        #expect(stage == .retired(.copiedFromAnotherMac))
        #expect(runner.wasCancelled)
    }

    /// A departure asked for an account whose device the server already destroyed sends nothing: no operation runs, the
    /// refusal names how the session ended, and the registry row is exactly as the retirement left it.
    @Test func aDepartureForAnAccountWhoseDeviceWasAlreadyRevokedRunsNothingAndNamesTheEnd() async throws {
        // Arrange
        let scene = try await RegistryScene.make()
        _ = try await AccountRetirement(registry: scene.registry).retire(scene.account, reason: .deviceRevoked(.hardLogout))
        let retired = try await scene.row()
        let runner = ScriptedRunner(end: .ended(.succeeded))
        let departure = scene.departure(runner: runner)

        // Act
        let outcome = await departure.depart(LogoutAllOperation(), consent: scene.consent, responder: CancellingResponder())
        let after = try await scene.row()

        // Assert
        #expect(outcome == .refused(.sessionAlreadyEnded(.retired(.deviceRevoked(.hardLogout)))))
        #expect(runner.ran.isEmpty)
        #expect(after == retired)
        #expect(after.stage == .retired(.deviceRevoked(.hardLogout)))
    }
}
