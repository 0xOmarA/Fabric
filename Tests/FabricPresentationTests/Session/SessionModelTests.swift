import FabricAccount
import FabricCore
import FabricPresentation
import FabricTestScratchTesting
import Testing

/// The session state as the UI renders it, over EI's real registry, credential store and custody check (ES 1.4.2;
/// C56, C59): an unreadable Keychain is a waiting state with no sign-in, and a revoked device's sheet deletes
/// nothing unless the removal is confirmed.
@MainActor
@Suite(.scratchDirectory, .timeLimit(.minutes(1)))
struct SessionModelTests {
    /// A relaunch while the Keychain refuses interaction shows `credentialsUnavailable` and offers no action at all
    /// (no sign-in); once the Keychain answers and this process's custody check publishes the key, the same model
    /// turns `active` without being rebuilt.
    @Test func keychainUnavailableShowsWaitingStateWithoutSignIn() async throws {
        // Arrange
        let fixture = try await SessionFixture.signedIn()
        fixture.keychain.setAnswering(false)
        let process = try fixture.relaunch()
        await process.attach()
        let model = SessionModel(account: fixture.account, facts: process.facts, removal: RegistryRemoval(registry: fixture.registry))
        await untilChanged({ model.state }, from: .loading)
        let waiting = model.state
        let waitingActions = model.actions
        let custodyWhileLocked = await process.checkCustody()

        // Act
        fixture.keychain.setAnswering(true)
        let custodyAfterUnlock = await process.checkCustody()
        await process.credentials.credentialsMayHaveChanged(fixture.account)
        await untilChanged({ model.state }, from: waiting)

        // Assert
        #expect(waiting == .account(.credentialsUnavailable(.interactionRequired)))
        #expect(waitingActions.isEmpty)
        #expect(!custodyWhileLocked)
        #expect(custodyAfterUnlock)
        #expect(model.state == .account(.active))
        #expect(model.actions.isEmpty)
    }

    /// A device the server revoked shows the retired-session sheet; dismissing it closes the sheet as "kept for
    /// history", constructs no consent and calls no removal, and leaves every file of the store, the sealing-key item
    /// and the registry stage exactly as they were.
    @Test func dismissingDeviceRevokedSheetDeletesNothing() async throws {
        // Arrange
        let fixture = try await SessionFixture.signedIn()
        try await fixture.transition(to: .retired(.deviceRevoked(.hardLogout)))
        let process = try fixture.relaunch()
        await process.attach()
        let removal = RegistryRemoval(registry: fixture.registry)
        let model = SessionModel(account: fixture.account, facts: process.facts, removal: removal)
        await untilChanged({ model.state }, from: .loading)
        model.presentRetiredSessionSheet()
        guard case .shown(let sheet) = model.sheet else {
            Issue.record("the retired-session sheet was not shown in state \(model.state)")
            return
        }
        let storeBefore = try fixture.storeDigests()
        let itemBefore = fixture.sealingItem

        // Act
        sheet.dismiss()
        let lookup = try await fixture.registry.account(fixture.account)

        // Assert
        #expect(model.state == .account(.deviceRevoked))
        #expect(model.actions == [.reviewRetiredSession])
        #expect(sheet.step == .closed(.keptForHistory))
        #expect(removal.consents.isEmpty)
        #expect(try fixture.storeDigests() == storeBefore)
        #expect(!storeBefore.isEmpty)
        #expect(fixture.sealingItem == itemBefore)
        #expect(itemBefore != nil)
        guard case .found(let row) = lookup else {
            Issue.record("the account's registry row is gone")
            return
        }
        #expect(row.stage == .retired(.deviceRevoked(.hardLogout)))
    }

    /// Only the confirmation step of the sheet reaches the removal: asking to remove shows the confirmation, and
    /// confirming hands exactly one consent for this account to the logout journal, which enters `loggingOut`.
    @Test func confirmedRemovalHandsOneConsentForTheAccountToTheJournal() async throws {
        // Arrange
        let fixture = try await SessionFixture.signedIn()
        try await fixture.transition(to: .retired(.deviceRevoked(.invalidGrant)))
        let process = try fixture.relaunch()
        await process.attach()
        let removal = RegistryRemoval(registry: fixture.registry)
        let model = SessionModel(account: fixture.account, facts: process.facts, removal: removal)
        await untilChanged({ model.state }, from: .loading)
        model.presentRetiredSessionSheet()
        guard case .shown(let sheet) = model.sheet else {
            Issue.record("the retired-session sheet was not shown in state \(model.state)")
            return
        }
        sheet.requestRemoval()
        let confirming = sheet.step
        let consentsBeforeConfirmation = removal.consents

        // Act
        await sheet.confirmRemoval()
        let lookup = try await fixture.registry.account(fixture.account)

        // Assert
        #expect(confirming == .confirmingRemoval)
        #expect(consentsBeforeConfirmation.isEmpty)
        #expect(removal.consents == [DestructiveConsent(confirming: .account(fixture.account))])
        #expect(sheet.step == .closed(.removalStarted))
        guard case .found(let row) = lookup else {
            Issue.record("the account's registry row is gone")
            return
        }
        #expect(row.stage == .loggingOut(.stoppingOwners))
    }
}
