import AppKit
import FabricAPI
import FabricCore
import FabricPresentation
import Testing
@testable import FabricAccount
@testable import FabricUI

/// The grade B findings of first run and Settings fixed with A9's branch (the second audit's parts 3a and 3c): the
/// reset's sign-out line (F3), a backup key entered on Verify This Mac (F5), Set Up Recovery's failure reason with Try
/// Again (F6), Use Another Device only where a device can verify
/// (F10), and Block Someone only for a user ID (S10). Pages are drawn in the setup window's real layout.
@MainActor
struct FirstRunAndSettingsBItemsTests {
    /// F10: Verify This Mac offers Use Another Device only when another device can verify this one; with recovery only,
    /// Use Recovery Key alone. F7: Keep Your Messages Safe is left out where Set Up Recovery could only fail.
    @Test func firstRunOffersOnlyWaysThatCanWork() throws {
        // Arrange
        let recoveryOnly = FirstRunPlan(user: "@noor:example.org", hasIdentityWithOtherDevices: true, hasRecovery: true, canAskAnotherDevice: false)
        let both = FirstRunPlan(user: "@noor:example.org", hasIdentityWithOtherDevices: true, hasRecovery: true)

        let cannotSetUp = FirstRunPlan(user: "@noor:example.org", hasIdentityWithOtherDevices: false, hasRecovery: false, canSetUpRecovery: false)
        let canSetUp = FirstRunPlan(user: "@noor:example.org", hasIdentityWithOtherDevices: false, hasRecovery: false)

        // Act
        let onlyKey = Self.methods(on: recoveryOnly.page(.verify))
        let bothWays = Self.methods(on: both.page(.verify))

        // Assert
        #expect(onlyKey == [.verifyWithRecoveryKey])
        #expect(bothWays == [.verifyWithAnotherDevice, .verifyWithRecoveryKey])
        #expect(!cannotSetUp.steps.contains(.keepSafe))
        #expect(canSetUp.steps.contains(.keepSafe))
    }

    /// F5: a key backup key entered on the recovery key page opens the backup but verifies nothing: the page stops
    /// checking, says it was accepted and offers its ways again; it never spins until Back.
    @Test func aBackupKeyEnteredOnVerifyThisMacEndsTheCheck() throws {
        // Arrange
        let plan = FirstRunPlan(user: "@noor:example.org", hasIdentityWithOtherDevices: true, hasRecovery: true)
        let pages = FirstRunController(plan: plan, appIcon: nil, options: .fixed(.standard))
        let handler = BRecordingFirstRun()
        pages.handler = handler
        pages.perform(.verifyWithRecoveryKey)
        pages.pageView.onEdit(.recoveryKey, "EsTc LW2K PGiF wKEo 5mQn Abcd Efgh Jkmn Pqrs Tuvw Xyz2 3456")
        pages.perform(.submitRecoveryKey)
        let checking = pages.stage

        // Act
        pages.backupKeyAccepted("Your backup key was accepted.")
        let window = SetupFlowHarness.window(showing: pages.pageView)
        pages.pageView.layoutSubtreeIfNeeded()
        let drawn = Self.texts(in: pages.pageView)
        window.close()

        // Assert
        #expect(checking == .checkingKey)
        #expect(pages.stage == .page)
        #expect(!pages.page.isBusy)
        #expect(pages.page.parts.contains(.notice(.done("Your backup key was accepted."))))
        #expect(drawn.contains { $0.contains("Your backup key was accepted.") }, "\(drawn)")
        #expect(Self.methods(on: pages.page).contains(.verifyWithRecoveryKey))
    }

    /// F6: Set Up Recovery's failure says the action's own reason and offers Try Again, which makes the key again, as
    /// well as Later.
    @Test func aFailedSetUpSaysWhyAndOffersTryAgain() throws {
        // Arrange
        let plan = FirstRunPlan(user: "@noor:example.org", hasIdentityWithOtherDevices: false, hasRecovery: false)
        let pages = FirstRunController(plan: plan, appIcon: nil, options: .fixed(.standard))
        let handler = BRecordingFirstRun()
        pages.handler = handler
        pages.perform(.makeRecoveryKey)

        // Act
        pages.recoveryKeyFailed("This Mac is still setting up its encryption keys.")
        let failed = pages.page
        let window = SetupFlowHarness.window(showing: pages.pageView)
        pages.pageView.layoutSubtreeIfNeeded()
        let drawn = Self.texts(in: pages.pageView)
        window.close()
        pages.perform(.makeRecoveryKey)

        // Assert
        #expect(failed.footer.trailing?.action == .makeRecoveryKey)
        #expect(failed.footer.trailing?.title == SetupCopy.tryAgain)
        #expect(failed.footer.leading?.action == .skipStep)
        #expect(drawn.contains { $0.contains("This Mac is still setting up its encryption keys.") }, "\(drawn)")
        #expect(handler.calls == ["makeRecoveryKey", "makeRecoveryKey"])
        #expect(pages.stage == .makingKey)
    }

    /// F3: while "Sign out of your other devices" is checked, the reset page says under it that the keys only those
    /// devices hold go with them; unchecked, the line goes.
    @Test func resetSaysWhatSigningOutOtherDevicesLoses() throws {
        // Arrange
        let hosts = ValidationHosts(homeserver: try HomeserverURL(validating: "https://example.org"), identityServer: nil, issuer: nil)
        let session = PasswordResetSession(
            contact: .email("noor@example.org"), validation: ThreePidValidation(sid: "sid", clientSecret: "secret", submitURL: nil), hosts: hosts,
            interactiveSession: nil)
        var keeping = SetupPagesTests.named
        keeping.signsOutOtherDevices = false

        // Act
        let signingOut = SetupResetPages.page(
            .choosingPassword(session, nil), media: .email, server: SetupServer(name: "example.org"), context: SetupPagesTests.named, mismatch: false)
        let kept = SetupResetPages.page(.choosingPassword(session, nil), media: .email, server: SetupServer(name: "example.org"), context: keeping, mismatch: false)
        let view = SetupPageView(page: signingOut, appIcon: nil, options: .fixed(.standard))
        let window = SetupFlowHarness.window(showing: view)
        view.layoutSubtreeIfNeeded()
        let drawn = Self.texts(in: view)
        window.close()

        // Assert
        #expect(signingOut.parts.contains(.line(SetupLine(SetupCopy.signOutOthersLosesKeys, alignment: .leading))))
        #expect(!kept.parts.contains(.line(SetupLine(SetupCopy.signOutOthersLosesKeys, alignment: .leading))))
        #expect(drawn.contains { $0.contains("Encryption keys that only those devices hold") }, "\(drawn)")
    }

    /// S10: Block is on only for a text that parses as a user ID; text that cannot become one (a server named already, no
    /// leading @, a space, as a name has: A95) says so.
    @Test func blockSomeoneTakesOnlyAUserID() {
        // Arrange
        let typed = ["  @sam:example.org ", "@sam:"]

        // Act
        let valid = BlockEntry.user(in: typed[0])
        let broken = BlockEntry.user(in: typed[1])

        // Assert
        #expect(valid?.rawValue == "@sam:example.org")
        #expect(broken == nil)
        #expect(BlockEntry.problem(in: "@sam:") == PrivacyCopy.blockNotAUserID)
        #expect(BlockEntry.problem(in: "") == nil)
        #expect(BlockEntry.problem(in: "@sa") == nil)
        #expect(BlockEntry.problem(in: "paper scraps") == PrivacyCopy.blockNotAUserID)
        #expect(BlockEntry.problem(in: "sam") == PrivacyCopy.blockNotAUserID)
        #expect(BlockEntry.problem(in: "@sam:example.org") == nil)
    }

    /// The method rows' actions of `page`, in order.
    static func methods(on page: SetupPage) -> [SetupAction] {
        page.parts.compactMap { part in if case .method(let method) = part { method.action } else { nil } }
    }

    /// The strings the page's labels draw.
    static func texts(in view: NSView) -> [String] {
        view.subviews.flatMap { subview in [(subview as? NSTextField)?.stringValue].compactMap(\.self) + texts(in: subview) }
    }
}

/// A first-run handler that records which of its calls came, in order.
@MainActor
private final class BRecordingFirstRun: FirstRunHandling {
    /// The calls, by name.
    private(set) var calls: [String] = []

    /// Records it.
    func verifyWithAnotherDevice() { calls.append("verifyWithAnotherDevice") }
    /// Records it.
    func skippedWhileAsking() { calls.append("skippedWhileAsking") }
    /// Records a retry of the security overview.
    func retrySecurityOverview() { calls.append("retrySecurityOverview") }
    /// Records it.
    func enterRecovery(_ typed: String) { calls.append("enterRecovery") }
    /// Records it.
    func makeRecoveryKey() { calls.append("makeRecoveryKey") }
    /// Records it.
    func copy(_ key: String) { calls.append("copy") }
    /// Records it.
    func save(_ key: String) { calls.append("save") }
    /// Records it.
    func recoveryKeySaved(_ key: String) { calls.append("recoveryKeySaved") }
    /// Records it.
    func turnOnNotifications() { calls.append("turnOnNotifications") }
    /// Records it.
    func allowBackgroundItem() { calls.append("allowBackgroundItem") }
    /// Records it.
    func finished() { calls.append("finished") }
}
