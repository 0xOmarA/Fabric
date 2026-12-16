import AppKit
import FabricAccount
import FabricCore
import FabricE2EE
import FabricNotify
import FabricPresentation
import FabricProtocol
import FabricRuntime
import FabricStore
import FabricTestTime
import Testing

@testable import FabricUI

/// What the Settings panes draw from their facts (DESIGN.md 3.24): the encryption card's rows from the security overview
/// and its status strip from the running action, the keyword field's edits, the camera pop-up, the email and phone
/// card's states, the Devices card's arrow keys and the Agents pane's set-ups.
@MainActor
struct SettingsPaneRowsTests {
    /// An overview of `identity` and `recovery` whose key storage reads `keyStorage`.
    static func overview(
        _ identity: OwnIdentityState, recovery: SecretStorageState = .loaded(.configured), keyStorage: CryptoConfigurationVerdict = .consistent,
        backup: ServerKeyBackup = .present
    ) -> SecurityOverview {
        SecurityOverview(identity: identity, recovery: recovery, keyStorage: keyStorage, flows: [], serverBackup: backup)
    }

    /// Storage words an account's encrypted share in figures, also when it holds none ("Encrypted conversations use
    /// 0 bytes of it.", never "Zero kB") (3.24.11).
    @Test func storageWordsAnEmptyShareInFigures() {
        // Arrange
        let bytes: Int64 = 0

        // Act
        let empty = StorageCopy.encryptedShare(bytes)

        // Assert
        #expect(!empty.contains("Zero"), "\(empty)")
        #expect(empty.contains("0"), "\(empty)")
    }

    /// An unverified Mac is offered Verify This Mac… only while another device can verify it, and it opens the sheet that
    /// asks how (C-231), never a request to the other devices at once; with recovery set up and no other device it is
    /// offered the recovery key instead, and with neither only Reset Identity…, so no button starts a verification nothing
    /// can answer.
    @Test func thisMacOffersOnlyWhatCanVerifyIt() throws {
        // Arrange
        let other = try DeviceId("PIXEL8")
        let withVerifier = Self.overview(.thisDeviceUnverified(VerificationOptions(verifiers: [other], recovery: .configured)))
        let recoveryOnly = Self.overview(.thisDeviceUnverified(VerificationOptions(verifiers: [], recovery: .configured)))
        let nothing = Self.overview(.thisDeviceUnverified(VerificationOptions(verifiers: [], recovery: .notConfigured)), recovery: .loaded(.notConfigured), keyStorage: .noSecretStorage)

        // Act
        let verify = EncryptionRows.thisMac(withVerifier)
        let recover = EncryptionRows.thisMac(recoveryOnly)
        let reset = EncryptionRows.thisMac(nothing)

        // Assert
        #expect(verify.button == .sheet(PrivacyCopy.verifyMac, .verifyThisMac(VerifyThisMacChoices(anotherDevice: true, recoveryKey: true))))
        #expect(recover.button == .sheet(SecurityCopy.enterRecovery, .enterRecovery))
        #expect(recover.line == PrivacyCopy.macUnverifiedUseRecovery)
        #expect(reset.button == nil)
        #expect(reset.link == .action(SecurityCopy.resetIdentity, .resetIdentity))
    }

    /// One state that could offer Enter Recovery Key… on This Mac, Recovery and Key backup at once offers it once, on the
    /// first of them, and the later rows keep their other controls (C-233).
    @Test func enterRecoveryKeyIsOfferedOnce() {
        // Arrange
        let unverified = Self.overview(
            .thisDeviceUnverified(VerificationOptions(verifiers: [], recovery: .configured)), keyStorage: .backupKeyNotHeld)

        // Act
        let rows = EncryptionRows.all(unverified)

        // Assert
        let offering = rows.filter { $0.offers(.enterRecovery) }
        #expect(offering.count == 1, "\(rows)")
        #expect(rows.first?.offers(.enterRecovery) == true, "\(rows)")
        #expect(rows.last?.link == EncryptionRows.backup(unverified).link, "\(rows)")
        #expect(EncryptionRows.backup(unverified).offers(.enterRecovery))
    }

    /// While this Mac publishes its first identity (row K11), This Mac says it is being set up, with the progress mark and
    /// no control, whatever the identity state reads meanwhile: Create Identity would only wait, and the state is about to
    /// change. Past the bound, and once nothing publishes, the row is the identity state's own: Create Identity with no
    /// identity, the verified line once published.
    @Test(arguments: [OwnIdentityState.noIdentity, .thisDeviceUnverified(VerificationOptions(verifiers: [], recovery: .notConfigured))])
    func thisMacSaysItsIdentityIsBeingSetUpWhileItPublishes(identity: OwnIdentityState) {
        // Arrange
        let publishing = SecurityOverview(identity: identity, recovery: .loaded(.notConfigured), keyStorage: .noSecretStorage, flows: [], identityPublishing: .publishing)
        let overdue = SecurityOverview(identity: .noIdentity, recovery: .loaded(.notConfigured), keyStorage: .noSecretStorage, flows: [], identityPublishing: .overdue)
        let published = SecurityOverview(identity: .verified, recovery: .loaded(.notConfigured), keyStorage: .noSecretStorage, flows: [])

        // Act
        let whilePublishing = EncryptionRows.thisMac(publishing)
        let pastTheBound = EncryptionRows.thisMac(overdue)
        let afterwards = EncryptionRows.thisMac(published)

        // Assert
        #expect(whilePublishing == EncryptionRow(line: SecurityPaneCopy.settingUpIdentity, busy: true), "\(whilePublishing)")
        #expect(pastTheBound == EncryptionRow(line: SecurityPaneCopy.noIdentity, button: .action(SecurityPaneCopy.createIdentity, .bootstrapCrossSigning)))
        #expect(afterwards.line == PrivacyCopy.macVerified)
        #expect(!afterwards.busy)
    }

    /// Create Identity's own endings say what happened to it, not to recovery: its wait that gave up says this Mac is
    /// still setting up its keys without naming recovery, which Set Up Recovery's says; an identity another device made
    /// meanwhile was created, not changed, which a real change still says.
    @Test func createIdentitysEndingsSayWhatHappenedToIt() {
        // Arrange
        let results: [SecurityResult] = [
            .refused(.firstIdentityStillPublishing), .refused(.identityStillPublishing), .refused(.identityCreatedElsewhere),
            .identityOperationEnded(.concurrentReset),
        ]

        // Act
        let sentences = results.map(SecurityCopy.result)

        // Assert
        #expect(sentences[0] == "This Mac is still setting up its encryption keys. Nothing was changed; try again in a minute.")
        #expect(sentences[1].contains("which recovery protects"), "\(sentences[1])")
        #expect(sentences[2] == "Another of your devices created your identity at the same time. Its identity stands; verify this device to continue.")
        #expect(sentences[3].contains("changed your identity"), "\(sentences[3])")
    }

    /// Key backup reads the key storage verdict and whether the server holds a backup: an existing, trusted backup shows
    /// the checkbox on (a click turns it off); turned off, or no backup on the server although recovery is set up (the
    /// verdict is then `consistent`), shows it off (a click turns it on); a backup not read yet shows the loading line;
    /// and a backup this Mac cannot read offers the recovery key and Reset Key Backup….
    @Test func keyBackupRowFollowsTheVerdict() {
        // Arrange
        let on = Self.overview(.verified, keyStorage: .consistent)
        let off = Self.overview(.verified, keyStorage: .backupDisabledByPreference)
        let none = Self.overview(.verified, keyStorage: .consistent, backup: .absent)
        let unread = Self.overview(.verified, keyStorage: .consistent, backup: .notRead)
        let untrusted = Self.overview(.verified, keyStorage: .backupUntrusted)

        // Act
        let onRow = EncryptionRows.backup(on)
        let offRow = EncryptionRows.backup(off)
        let noneRow = EncryptionRows.backup(none)
        let unreadRow = EncryptionRows.backup(unread)
        let untrustedRow = EncryptionRows.backup(untrusted)

        // Assert
        #expect(onRow.toggle?.isOn == true)
        #expect(onRow.toggle?.action == .disableBackup)
        #expect(onRow.line == PrivacyCopy.backupOn)
        #expect(offRow.toggle?.action == .enableBackup)
        #expect(noneRow.toggle?.isOn == false)
        #expect(noneRow.toggle?.action == .enableBackup)
        #expect(noneRow.line == PrivacyCopy.backupOff)
        #expect(unreadRow.toggle == nil)
        #expect(unreadRow.line == PrivacyCopy.backupLoading)
        #expect(untrustedRow.toggle == nil)
        #expect(untrustedRow.button == .sheet(SecurityCopy.enterRecovery, .enterRecovery))
        #expect(untrustedRow.link == .sheet(SecurityCopy.resetBackup, .resetBackup))
    }

    /// Reset Key Backup… asks for the recovery key first while recovery is set up, so the new backup key is stored under
    /// the default key (EI 1.27): the link opens the reset's sheet, whose Continue resets with what the user typed (a
    /// recovery key or a passphrase) and waits for something typed, and whose Reset Without Recovery Key goes on without
    /// it, which the confirmation then says leaves the new backup openable only on this Mac. Without recovery there is no
    /// key to ask for, and the link starts the reset at once.
    @Test func resetKeyBackupAsksForTheRecoveryKeyFirst() {
        // Arrange
        let configured = Self.overview(.verified, keyStorage: .backupKeyMismatchesBackupVersion)
        let unconfigured = Self.overview(.verified, recovery: .loaded(.notConfigured), keyStorage: .backupUntrusted)
        let key = "EsTc 9Rz2 Kd7m Qp4x Lw8n Hy3v Bt6j Fg5c Zs2k Nr9e Xu4a Mq7w"

        // Act
        let asking = EncryptionRows.backup(configured).link
        let direct = EncryptionRows.backup(unconfigured).link
        let withKey = ResetBackupSheet.action(typed: key, withoutKey: false)
        let withPassphrase = ResetBackupSheet.action(typed: "correct horse", withoutKey: false)
        let nothingTyped = ResetBackupSheet.action(typed: "", withoutKey: false)
        let withoutKey = ResetBackupSheet.action(typed: "", withoutKey: true)

        // Assert
        #expect(asking == .sheet(SecurityCopy.resetBackup, .resetBackup))
        #expect(asking?.accountAction == .recoveryAndBackup)
        #expect(direct == .action(SecurityCopy.resetBackup, .resetBackup(nil)))
        #expect(withKey == .resetBackup(.recoveryKey(RecoveryKeyText(key))))
        #expect(withPassphrase == .resetBackup(.passphrase(Passphrase("correct horse"))))
        #expect(nothingTyped == nil)
        #expect(withoutKey == .resetBackup(nil))
        #expect(withKey?.consequences == [.oldBackupUnusable])
        #expect(withoutKey?.consequences == [.oldBackupUnusable, .newBackupOnlyOnThisMac])
    }

    /// A backup key stored only under an older recovery key (a reset by a Mac that did not hold it, EI 1.28 step 12 c): the
    /// Recovery row's repair sheet asks for the current key and the older one, and with both re-encrypts, obtaining the
    /// backup key with the older one; the Key backup row offers Reset Key Backup… for a user who no longer has it. A Mac
    /// that holds no key for a trusted backup offers the recovery key and the reset as an unreadable backup does.
    @Test func backupKeyUnderAnOlderKeyOffersTheOlderKeyAndTheReset() throws {
        // Arrange
        let older = try SecretStorageKeyId("older")
        let underOlder = Self.overview(.verified, keyStorage: .secretEncryptedWithNonDefaultKey(.megolmBackupV1, older))
        let notHeld = Self.overview(.verified, keyStorage: .backupKeyNotHeld)
        let offer = SecurityRepairOffer(CryptoConfigurationVerdict.secretEncryptedWithNonDefaultKey(.megolmBackupV1, older).repair)

        // Act
        let recovery = EncryptionRows.recovery(underOlder)
        let backup = EncryptionRows.backup(underOlder)
        let notHeldRow = EncryptionRows.backup(notHeld)
        let withOlder = RepairSheet.action(of: offer, typed: "current words", older: "older words")
        let withoutOlder = RepairSheet.action(of: offer, typed: "current words", older: "")

        // Assert
        #expect(recovery.button == .sheet(SecurityCopy.enterRecovery, .repair(.reencryptUnderDefault(secret: .megolmBackupV1, key: older))))
        #expect(backup.line == PrivacyCopy.backupUnderOlderKey)
        #expect(backup.link == .sheet(SecurityCopy.resetBackup, .resetBackup))
        #expect(backup.toggle == nil)
        #expect(notHeldRow.line == PrivacyCopy.backupUnreadable)
        #expect(notHeldRow.button == .sheet(SecurityCopy.enterRecovery, .enterRecovery))
        #expect(notHeldRow.link == .sheet(SecurityCopy.resetBackup, .resetBackup))
        #expect(
            withOlder
                == .reencryptUnderDefault(
                    defaultKey: .passphrase(Passphrase("current words")), otherKey: .passphrase(Passphrase("older words")), obtaining: .megolmBackupV1))
        #expect(withoutOlder == .reencryptUnderDefault(defaultKey: .passphrase(Passphrase("current words")), otherKey: nil, obtaining: .megolmBackupV1))
    }

    /// A backup reset that ended because the old backup holds keys this Mac could not restore names the server's count and
    /// offers Reset Anyway…, the same reset accepting the loss of exactly that count, which asks for confirmation again and
    /// names the loss (EI 1.27, C73); no other end offers it.
    @Test func consentRequiredOffersTheResetAcceptingTheCountedLoss() {
        // Arrange
        let entry = RecoveryEntry.passphrase(Passphrase("correct horse"))
        let asked = SecurityActionState.finished(.resetBackup(entry), .consentRequired(keysAtRisk: 12))
        let askedWithoutKey = SecurityActionState.finished(.resetBackup(nil), .consentRequired(keysAtRisk: 1))
        let other = SecurityActionState.finished(.resetBackup(entry), .identityOperationEnded(.backupVersionChanged))

        // Act
        let strip = EncryptionStatus(asked)
        let followUp = asked.followUp
        let withoutKey = askedWithoutKey.followUp

        // Assert
        #expect(followUp == .resetBackupLosingKeys(entry, keysAtRisk: 12))
        #expect(
            strip == .finished(sentence: SecurityCopy.result(.consentRequired(keysAtRisk: 12)), succeeded: false, recoveryKey: nil, followUp: followUp))
        #expect(SecurityCopy.result(.consentRequired(keysAtRisk: 12)).contains("12 message keys"))
        #expect(followUp?.consequences == [.oldBackupUnusable, .keysOnlyInOldBackupLost(12)])
        #expect(withoutKey?.consequences == [.oldBackupUnusable, .keysOnlyInOldBackupLost(1), .newBackupOnlyOnThisMac])
        #expect(followUp?.needsConfirmation == true)
        #expect(other.followUp == nil)
    }

    /// A first read of the security overview that failed is said, with Try Again, instead of leaving This Mac, Recovery
    /// and Key backup on their loading lines; a later read that failed keeps the last overview, and no read yet is loading.
    @Test func encryptionCardSaysAFailedRead() {
        // Arrange
        let overview = Self.overview(.verified)

        // Act
        let failed = EncryptionRead(.failed(.diskFull))
        let kept = EncryptionRead(.failedKeeping(overview, .diskFull))
        let loading = EncryptionRead(.loading)
        let none = EncryptionRead(nil)

        // Assert
        #expect(failed == .failed)
        #expect(failed.overview == nil)
        #expect(kept == .retained(overview))
        #expect(kept.overview == overview)
        #expect(kept.warning == PrivacyCopy.encryptionRetained)
        #expect(EncryptionRead(.loaded(overview)).warning == nil)
        #expect(loading == .loading)
        #expect(none == .loading)
    }

    /// Recovery that is set up offers Change Recovery Key… and Enter Recovery Key…, and a key storage that misses secrets
    /// offers the repair's recovery key; every control is gated by the account action its work is.
    @Test func recoveryRowOffersTheRecoveryKeyAndTheRepair() throws {
        // Arrange
        let configured = Self.overview(.verified)
        let missing = Self.overview(.verified, keyStorage: .crossSigningMissingFromSecretStorage)
        let stale = try [SecretStorageKeyId("previous"), SecretStorageKeyId("older")]
        let copies = Self.overview(.verified, keyStorage: .secretAlsoEncryptedUnderOtherKeys(.crossSigningMaster, stale))

        // Act
        let removal = EncryptionRows.recovery(copies)
        let row = EncryptionRows.recovery(configured)
        let repair = EncryptionRows.recovery(missing)

        // Assert
        #expect(row.button == .sheet(SecurityCopy.changeRecoveryKey, .changeRecoveryKey))
        #expect(row.link == .sheet(SecurityCopy.enterRecovery, .enterRecovery))
        #expect(repair.button == .sheet(SecurityCopy.enterRecovery, .repair(.storeHeldSecrets)))
        #expect(removal.button == .action(PrivacyCopy.removeOldCopies, .removeOtherCopies(.crossSigningMaster, stale)))
        #expect(row.link?.accountAction == .recoveryAndBackup)
        #expect(EncryptionRows.messageKeys.map(\.accountAction) == [.exportKeys, .importKeys])
    }

    /// Change Recovery Key… shows only beside a verified Mac whose keys are the published ones (third audit SE7): while
    /// this Mac's keys no longer match the account's (another device reset the identity) or this Mac is not verified, it
    /// could only fail, so the Recovery row offers Enter Recovery Key… alone.
    @Test func changeRecoveryKeyShowsOnlyBesideAVerifiedMac() throws {
        // Arrange
        let phone = try DeviceId("PHONE")
        let mismatched = Self.overview(.verified, keyStorage: .privateKeysMismatchPublished([]))
        let unverified = Self.overview(.thisDeviceUnverified(VerificationOptions(verifiers: [phone], recovery: .configured)))
        let verified = Self.overview(.verified)

        // Act
        let rows = [mismatched, unverified].map(EncryptionRows.recovery)
        let offered = EncryptionRows.recovery(verified)

        // Assert
        for row in rows {
            #expect(row.line == SecurityPaneCopy.recoveryConfigured)
            #expect(row.button == nil)
            #expect(row.link == .sheet(SecurityCopy.enterRecovery, .enterRecovery))
        }
        #expect(offered.button == .sheet(SecurityCopy.changeRecoveryKey, .changeRecoveryKey))
    }

    /// Reset Key Backup… on an account without recovery says the new backup opens elsewhere once recovery is set up,
    /// never "Until you enter your recovery key" for a key that does not exist (third audit SE8); with recovery set up
    /// the confirmation still names the recovery key.
    @Test func resetWithoutRecoveryNeverAsksForARecoveryKey() {
        // Arrange
        let asking = SecurityActionState.confirming(.resetBackup(nil))

        // Act
        let withoutRecovery = EncryptionStatus(asking, recoveryMissing: true)
        let withRecovery = EncryptionStatus(asking, recoveryMissing: false)

        // Assert
        #expect(
            withoutRecovery
                == .confirming(
                    title: SecurityCopy.confirmationTitle(.resetBackup(nil)),
                    consequences: [SecurityCopy.consequence(.oldBackupUnusable), "Only this Mac can open the new backup until you set up recovery."]))
        #expect(
            withRecovery
                == .confirming(
                    title: SecurityCopy.confirmationTitle(.resetBackup(nil)),
                    consequences: [SecurityCopy.consequence(.oldBackupUnusable), "Until you enter your recovery key, only this Mac can open the new backup."]))
    }

    /// The repair sheet's and Reset Key Backup's buttons start nothing while another action runs or a recovery key is
    /// shown (third audit SE6): they are drawn disabled, rather than closing the sheet on a press `begin` drops.
    @Test func repairAndResetSheetsWaitWhileAnotherActionRuns() {
        // Arrange
        let offer = SecurityRepairOffer.storeHeldSecrets

        // Act
        let repairIdle = RepairSheet.action(of: offer, typed: "current words", older: "", busy: false)
        let repairBusy = RepairSheet.action(of: offer, typed: "current words", older: "", busy: true)
        let resetIdle = ResetBackupSheet.action(typed: "current words", withoutKey: false, busy: false)
        let resetBusy = ResetBackupSheet.action(typed: "current words", withoutKey: false, busy: true)
        let withoutKeyIdle = ResetBackupSheet.action(typed: "", withoutKey: true, busy: false)
        let withoutKeyBusy = ResetBackupSheet.action(typed: "", withoutKey: true, busy: true)

        // Assert
        #expect(repairIdle == .storeHeldSecrets(.passphrase(Passphrase("current words"))))
        #expect(repairBusy == nil)
        #expect(resetIdle == .resetBackup(.passphrase(Passphrase("current words"))))
        #expect(resetBusy == nil)
        #expect(withoutKeyIdle == .resetBackup(nil))
        #expect(withoutKeyBusy == nil)
    }

    /// A recovery key "shown only now" stays until Done (third audit SE2): while the strip shows it, the card's controls
    /// wait and the model starts nothing, so pressing Back up message keys right under it neither wipes the key nor
    /// runs; Done takes the key away and the controls work again. A finished action without a key keeps nothing back.
    @Test func aShownRecoveryKeyHoldsTheCardUntilDone() async throws {
        // Arrange
        let key = try AccountKey("0123456789abcdef0123456789abcdef")
        let gateway = ScriptedSecurityGateway { action, _ in
            if case .setUpRecovery = action {
                return .completed(.recoveryKeyCreated(RecoveryKeyText("EsTc aaaa bbbb")))
            }
            return .completed(.done)
        }
        let actions = SecurityActionModel(account: key, gateway: gateway, stages: UIAStageModel(time: ManualTimeSource().timeSource), time: ManualTimeSource().timeSource)
        actions.begin(.setUpRecovery(.randomKey))
        await actions.settled()
        let shown = EncryptionStatus(actions.state)

        // Act
        actions.begin(.enableBackup)
        await actions.settled()
        let afterPress = EncryptionStatus(actions.state)
        let busyWithKey = actions.isBusy
        actions.dismiss()
        actions.begin(.enableBackup)
        await actions.settled()
        let afterDone = actions.state

        // Assert
        guard case .finished(_, true, let words?, nil) = shown else {
            Issue.record("no recovery key shown: \(shown)")
            return
        }
        #expect(shown.isBusy)
        #expect(busyWithKey)
        #expect(afterPress == shown)
        #expect(words.contains("EsTc"))
        #expect(gateway.calls.map(\.action) == [.setUpRecovery(.randomKey), .enableBackup])
        #expect(afterDone == .finished(.enableBackup, .completed(.done)))
        #expect(!EncryptionStatus(afterDone).isBusy)
        #expect(!actions.isBusy)
    }

    /// The status strip says how an action ended, also when it was refused or failed, and waits for confirmation with
    /// what a destructive action loses; the card's controls wait while it does.
    @Test func statusStripSaysEveryEnd() {
        // Arrange
        let refused = SecurityActionState.finished(.enableBackup, .refused(.recoveryNotLoaded))
        let failed = SecurityActionState.finished(.resetBackup(nil), .failed(.internalFault))
        let confirming = SecurityActionState.confirming(.resetBackup(.passphrase(Passphrase("correct horse"))))

        // Act
        let refusedStrip = EncryptionStatus(refused)
        let failedStrip = EncryptionStatus(failed)
        let confirmingStrip = EncryptionStatus(confirming)

        // Assert
        #expect(refusedStrip == .finished(sentence: SecurityCopy.result(.refused(.recoveryNotLoaded)), succeeded: false, recoveryKey: nil, followUp: nil))
        #expect(failedStrip == .finished(sentence: SecurityCopy.result(.failed(.internalFault)), succeeded: false, recoveryKey: nil, followUp: nil))
        #expect(confirmingStrip == .confirming(title: SecurityCopy.confirmationTitle(.resetBackup(nil)), consequences: [SecurityCopy.consequence(.oldBackupUnusable)]))
        #expect(confirmingStrip.isBusy)
        #expect(EncryptionStatus(.idle) == .none)
    }

    /// Pasting two keywords adds both, taking two words out removes both, and a keyword that arrived from another device
    /// while the person types is never removed by a commit.
    @Test func keywordFieldKeepsEveryEdit() {
        // Arrange
        let coordinator = KeywordEdits(keywords: ["fabric"])

        // Act
        let pasted = coordinator.added(["deploy", " outage", "fabric"])
        coordinator.follow(["fabric", "deploy", "outage", "synced"], editing: true, settled: true)
        let deleted = coordinator.removed(now: ["fabric"])

        // Assert
        #expect(pasted == [.addKeyword("deploy"), .addKeyword("outage")])
        #expect(deleted == [.removeKeyword("deploy"), .removeKeyword("outage")])
        #expect(coordinator.known == ["fabric", "synced"])
    }

    /// A read that lags behind the field's writes in flight loses none of its edits: deleting a keyword just added,
    /// before its write landed, removes it, and adding back a keyword just deleted adds it again.
    @Test func keywordFieldKeepsItsEditsInFlightAcrossALaggingRead() {
        // Arrange
        let coordinator = KeywordEdits(keywords: ["fabric"])

        // Act
        let add = coordinator.added(["deploy"])
        coordinator.follow(["fabric"], editing: true, settled: false)
        let undoAdd = coordinator.removed(now: ["fabric"])
        let remove = coordinator.removed(now: [])
        coordinator.follow(["fabric", "deploy"], editing: true, settled: false)
        let readd = coordinator.added(["fabric"])
        coordinator.follow(["deploy"], editing: true, settled: false)
        let known = coordinator.known

        // Assert
        #expect(add == [.addKeyword("deploy")])
        #expect(undoAdd == [.removeKeyword("deploy")])
        #expect(remove == [.removeKeyword("fabric")])
        #expect(readd == [.addKeyword("fabric")])
        #expect(known == ["fabric"])
    }

    /// The keyword area (3.24.5) is Slack's plain text area: it shows the account's keywords separated by commas, and a
    /// commit of its text removes each word taken out and adds each new word (trimmed, once, split at commas and new
    /// lines), in that order; a commit that changes nothing writes nothing, and a keyword from another device that the
    /// area never showed is never removed.
    @Test func keywordAreaCommitsItsWords() {
        // Arrange
        let edits = KeywordEdits(keywords: ["fabric", "deploy"])
        let shownText = KeywordEdits.text(of: edits.shown)

        // Act
        let unchanged = edits.commit("fabric,deploy")
        let changed = edits.commit(" fabric , outage\nrelease, outage ,, ")
        edits.follow(["fabric", "outage", "release", "synced"], editing: true, settled: false)
        let afterSync = edits.commit("fabric, outage")

        // Assert
        #expect(shownText == "fabric, deploy")
        #expect(KeywordEdits.words(in: " a, b\nc,, a ") == ["a", "b", "c"])
        #expect(unchanged.isEmpty)
        #expect(changed == [.removeKeyword("deploy"), .addKeyword("outage"), .addKeyword("release")])
        #expect(afterSync == [.removeKeyword("release")])
        #expect(edits.known == ["fabric", "outage", "synced"])
    }

    /// Keyword edits made while a change is in flight wait for it and then go out in order, none dropped.
    @Test func keywordEditsWaitForTheChangeInFlight() async {
        // Arrange
        let release = Gate()
        let controller = ScriptedNotificationController {
            await release.wait()
            return .applied
        }
        let model = NotificationSettingsModel(
            snapshot: NotificationSettingsSnapshot(
                effective: .on, deviceDelivery: .on, privacy: .full, receipts: .publicReceipt, background: .on, agent: .running, groupRooms: .everyMessage,
                directChats: .on, calls: .on, invites: .on, keywords: ["fabric"], everythingOff: false),
            controller: controller, time: ManualTimeSource().timeSource)

        // Act
        model.applyKeywords([.addKeyword("deploy"), .addKeyword("outage")])
        await model.awaitHeld(at: release)
        model.applyKeywords([.removeKeyword("fabric")])
        release.open()
        await model.settled()

        // Assert
        #expect(controller.changes == [.rule(.addKeyword("deploy")), .rule(.addKeyword("outage")), .rule(.removeKeyword("fabric"))])
        #expect(model.waitingKeywordEdits == 0)
    }

    /// The camera pop-up keys the choice by the camera's identifier: a list that changed order still shows the pinned
    /// camera, and a pinned camera that is not connected shows System Default.
    @Test func cameraChoiceFollowsTheDeviceNotItsPlace() {
        // Arrange
        let studio = CameraDescription(uniqueID: "CAM-STUDIO", name: "Studio Display Camera")
        let builtIn = CameraDescription(uniqueID: "CAM-BUILTIN", name: "FaceTime HD Camera")

        // Act
        let before = CameraRow.index(of: "CAM-STUDIO", in: [studio, builtIn])
        let reordered = CameraRow.index(of: "CAM-STUDIO", in: [builtIn, studio])
        let unplugged = CameraRow.index(of: "CAM-STUDIO", in: [builtIn])

        // Assert
        #expect(before == 1)
        #expect(reordered == 2)
        #expect(unplugged == 0)
        #expect(CameraRow.camera(at: 2, in: [builtIn, studio]) == "CAM-STUDIO")
        #expect(CameraRow.camera(at: 0, in: [builtIn, studio]) == nil)
    }

    /// The email and phone card says "No Email or Phone" only for an answer that lists none: while it is read and after a
    /// failed read it says so instead.
    @Test func emailAndPhoneCardTellsItsStates() {
        // Arrange
        let cards = [ContactsCard.loading, .failed, .listed([])]

        // Act
        let lines = cards.map(\.line)

        // Assert
        #expect(lines == [AccountFormCopy.contactsLoading, AccountFormCopy.contactsFailed, AccountFormCopy.noEmailOrPhone])
        #expect(ContactsCard.failed.addresses.isEmpty)
        #expect(ContactsCard.listed(["ava@example.org"]).addresses == ["ava@example.org"])
    }

    /// ↑ and ↓ choose the device above and below in the Devices card, within the list; with none chosen the first.
    @Test func devicesArrowKeysChooseTheNextDevice() throws {
        // Arrange
        let devices = try ["APPROLEDEV", "OLDLAPTOP", "PIXEL8"].map { try DeviceId($0) }

        // Act
        let down = DeviceChoice.moved(from: devices[0], in: devices, by: 1)
        let pastEnd = DeviceChoice.moved(from: devices[2], in: devices, by: 1)
        let up = DeviceChoice.moved(from: devices[1], in: devices, by: -1)
        let none = DeviceChoice.moved(from: nil, in: devices, by: 1)

        // Assert
        #expect(down == devices[1])
        #expect(pastEnd == devices[2])
        #expect(up == devices[0])
        #expect(none == devices[0])
    }

    /// The Devices card keeps a device chosen after the chosen one was signed out: the first listed device takes its
    /// place, so the card stays highlighted and Rename… and Sign Out… stay under it.
    @Test func devicesKeepAChoiceAfterTheChosenDeviceGoes() throws {
        // Arrange
        let devices = try ["APPROLEDEV", "PIXEL8"].map { try DeviceId($0) }
        let signedOut = try DeviceId("OLDLAPTOP")

        // Act
        let afterSignOut = DeviceChoice.current(signedOut, in: devices)
        let kept = DeviceChoice.current(devices[1], in: devices)
        let none = DeviceChoice.current(nil, in: devices)
        let empty = DeviceChoice.current(signedOut, in: [])

        // Assert
        #expect(afterSignOut == devices[0])
        #expect(kept == devices[1])
        #expect(none == devices[0])
        #expect(empty == nil)
    }

    /// Copy Setup writes agent access 3.9's set-up for each target with the helper's path, and the Agents row counts the
    /// requests waiting.
    @Test func agentSetupsNameTheHelper() {
        // Arrange
        let helper = "/Applications/Fabric.app/Contents/Helpers/fabric-mcp"
        let facts = AgentsFacts(
            access: .known(true),
            apps: .listed([
                AgentAppRow(id: "K7Q-42F", name: "Claude Code", status: AgentsCopy.waiting, request: "K7Q-42F"),
                AgentAppRow(id: "ab", name: "Claude Desktop", status: AgentsCopy.canRead),
            ]), helperPath: helper)

        // Act
        let setups = (0..<AgentsCopy.targets.count).map { AgentsCopy.setup(target: $0, helperPath: helper) }

        // Assert
        #expect(setups[0] == "claude mcp add --scope user fabric -- \"\(helper)\"")
        #expect(setups[1] == "claude mcp add --scope user fabric-live -- \"\(helper)\" --claude-channel")
        #expect(setups[2] == "{\"mcpServers\": {\"fabric\": {\"command\": \"\(helper)\"}}}")
        #expect(setups[3] == "codex mcp add fabric -- \"\(helper)\"")
        #expect(setups[4] == "[mcp_servers.fabric]\ncommand = \"\(helper)\"")
        #expect(setups[5] == "opencode mcp add fabric --global -- \"\(helper)\"")
        #expect(setups[6] == "{\"mcp\": {\"servers\": {\"fabric\": {\"type\": \"local\", \"command\": [\"\(helper)\"]}}}}")
        #expect(setups[7] == helper)
        #expect(setups.count == 8)
        #expect(facts.pendingRequests == 1)
        #expect(AgentsFacts(access: .known(false), apps: .reading, helperPath: helper).enabled == false)
    }

    /// What Review… does on a chosen row of the apps card (agent access 4.4 step 7, 4.2): a waiting request opens its
    /// approval sheet and an app with new abilities its review, while a decided app and a damaged request offer none.
    @Test func onlyWaitingRequestsAndNewAbilitiesOfferReview() {
        // Arrange
        let rows = [
            AgentAppRow(id: "K7Q-42F", name: "Claude Code", status: AgentsCopy.waiting, request: "K7Q-42F"),
            AgentAppRow(id: "ab", name: "Claude Desktop", status: AgentsCopy.newAbilities, newAbilities: true),
            AgentAppRow(id: "cd", name: "Zed", status: AgentsCopy.canRead),
            AgentAppRow(id: "ef", name: AgentsCopy.damagedRequest, status: AgentsCopy.damagedRequestStatus),
        ]

        // Act
        let reviews = rows.map(\.review)

        // Assert
        #expect(reviews == [.review("K7Q-42F"), .reviewAbilities("ab"), nil, nil])
    }

    /// The live Key backup row says how many keys are still on their way while the backup runs, and that another device
    /// turned the backup off when one did; otherwise its usual on and off lines.
    @Test func keyBackupRowSaysProgressAndWhoTurnedItOff() {
        // Arrange
        func overview(_ verdict: CryptoConfigurationVerdict, _ choice: KeyBackupChoice, _ activity: KeyBackupActivity) -> SecurityOverview {
            SecurityOverview(
                identity: .verified, recovery: .loaded(.configured), keyStorage: verdict, flows: [], backup: KeyBackupFacts(choice: choice, activity: activity),
                serverBackup: .present)
        }

        // Act
        let many = EncryptionRows.backup(overview(.consistent, .enabled, .backingUp(remaining: 12)))
        let one = EncryptionRows.backup(overview(.consistent, .enabled, .backingUp(remaining: 1)))
        let done = EncryptionRows.backup(overview(.consistent, .enabled, .upToDate))
        let elsewhere = EncryptionRows.backup(overview(.backupDisabledByPreference, .disabled(.anotherDevice), .notBackingUp))
        let here = EncryptionRows.backup(overview(.backupDisabledByPreference, .disabled(.thisMac), .notBackingUp))

        // Assert
        #expect(many.line == "Backing up… 12 keys left.")
        #expect(one.line == "Backing up… 1 key left.")
        #expect(done.line == PrivacyCopy.backupOn)
        #expect(elsewhere.line == "Key backup was turned off on another device.")
        #expect(elsewhere.toggle?.isOn == false)
        #expect(here.line == PrivacyCopy.backupOff)
    }

    /// Unchecking Key backup in Privacy & Security asks "Turn off key backup?" in the card's confirmation strip, saying
    /// what it loses, and sends nothing; Cancel sends nothing; Continue runs `disableBackup` once; checking runs
    /// `enableBackup` at once.
    @Test func uncheckingKeyBackupInThePaneAsksThenDisables() async throws {
        // Arrange
        let key = try AccountKey("0123456789abcdef0123456789abcdef")
        let gateway = ScriptedSecurityGateway(returning: .completed(.done))
        let actions = SecurityActionModel(account: key, gateway: gateway, stages: UIAStageModel(time: ManualTimeSource().timeSource), time: ManualTimeSource().timeSource)
        let account = SettingsAccount(key: key, userId: try UserId("@ava:example.org"), displayName: UserText("Ava Chen"), access: .member)
        let facts = PrivacyFacts(account: account, server: "example.org", allowInvitations: nil, blocked: nil, sharingPolicy: nil)
        let model = PrivacyPaneModel(facts: facts, security: nil, securityActions: actions) { _ in }

        // Act
        model.setKeyBackup(false)
        let asked = EncryptionStatus(actions.state)
        let callsWhileAsking = gateway.calls
        actions.decline()
        let afterCancel = gateway.calls
        model.setKeyBackup(false)
        actions.confirm()
        await actions.settled()
        let afterTurnOff = gateway.calls
        model.setKeyBackup(true)
        await actions.settled()

        // Assert
        #expect(asked == .confirming(title: "Turn off key backup?", consequences: [SecurityCopy.consequence(.newKeysNotBackedUp)]))
        #expect(callsWhileAsking.isEmpty)
        #expect(afterCancel.isEmpty)
        #expect(afterTurnOff == [SecurityCall(action: .disableBackup, consent: nil)])
        #expect(gateway.calls == [SecurityCall(action: .disableBackup, consent: nil), SecurityCall(action: .enableBackup, consent: nil)])
    }
}
