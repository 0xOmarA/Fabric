import FabricAPI
@testable import FabricAppRole
import FabricCore
import FabricPresentation
import FabricTestScratchTesting
import FabricTestTime
import FabricUI
import Synchronization
import Testing

/// A password sheet that another form replaces (the fourth audit's S-B1): its operation is answered Cancel, ends
/// cancelled, and the account's next prompt shows its sheet again. Before, the sheet closed with its operation still
/// waiting for an answer, and no later prompt of the account showed.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct PasswordSheetReplacedCompositionTests {
    /// Change Password asks for the password; the space explorer, a form that holds nothing typed, opens on the window
    /// meanwhile (Browse opens in the window's pane and New Room keeps the prompt waiting for its typed text). The change
    /// ends cancelled with nothing sent but its first request; a second change shows the password sheet again.
    @Test func aReplacedPasswordSheetCancelsItsOperationAndTheNextPromptShows() async throws {
        // Arrange
        let open = try await AccountSecurityCompositionTests.launch(.legacy(capabilities: "{}"))
        await open.waitUntilOwned()
        let transport = open.scene.transport
        let path = "/_matrix/client/v3/account/password"
        transport.answer(.post, path, status: 401, body: SettingsCompositionTests.passwordChallenge)
        let stages = open.session.settings.stages
        let security = open.session.settings.accountSecurity
        let firstEnd = PasswordChangeEnd()
        let first = open.scene.time.activity.root("test.changePassword") {
            firstEnd.set(await security.changePassword(current: nil, new: "N3w-Passw0rd!", otherSessions: .keep))
        }
        await open.scene.settle { SettingsCompositionTests.showsStageSheet(open.window.form, of: stages) }

        // Act
        open.window.presentSpaceExplorer(of: open.rooms[0])
        await open.scene.settle { firstEnd.outcome != nil }
        let replaced: Bool = if case .spaceExplorer? = open.window.form?.kind { true } else { false }
        let ended = firstEnd.outcome
        first.cancel()
        let sentByFirst = transport.count(.post, path)
        let secondEnd = PasswordChangeEnd()
        let second = open.scene.time.activity.root("test.changePasswordAgain") {
            secondEnd.set(await security.changePassword(current: nil, new: "N3w-Passw0rd!", otherSessions: .keep))
        }
        await open.scene.settle { SettingsCompositionTests.showsStageSheet(open.window.form, of: stages) }
        let shownAgain = SettingsCompositionTests.showsStageSheet(open.window.form, of: stages)
        stages.cancel()
        await open.scene.settle { secondEnd.outcome != nil }
        let secondEnded = secondEnd.outcome
        second.cancel()
        await open.close()

        // Assert
        #expect(replaced)
        #expect(ended == .cancelled)
        #expect(sentByFirst == 1)
        #expect(shownAgain)
        #expect(secondEnded == .cancelled)
    }
}

/// How a password change the test started ended, once it did; a change that never ends leaves it nil, and the test's
/// settle fails at rest rather than waiting on it.
private final class PasswordChangeEnd: Sendable {
    /// The outcome, once the change ended.
    private let ended = Mutex<PasswordChangeOutcome?>(nil)

    /// The outcome.
    var outcome: PasswordChangeOutcome? {
        ended.withLock { $0 }
    }

    /// The change ended with `outcome`.
    func set(_ outcome: PasswordChangeOutcome) {
        ended.withLock { $0 = outcome }
    }
}
