import AppKit
import FabricAccount
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricTestScratchTesting
import FabricUI
import Foundation
import Synchronization
import Testing

/// The window's Settings shows the process's server sign-out notices (EI 1.11, H-4) under the account rows, with no
/// account listed as signed in (the last account signed out), and a press on a notice's button reaches the process with
/// that notice's account and kind; once the process no longer lists the notice, the row goes.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct SignOutNoticeCompositionTests {
    /// Settings opened while no account is listed draws the "could not end" notice; Dismiss reaches the process, which
    /// then lists none, and the row goes.
    @Test func settingsWithNoAccountShowsTheNoticeAndItsButtonReachesTheProcess() async throws {
        // Arrange
        let (open, listing, parts) = try await SettingsOpenersCompositionTests.launch(benFirst: false)
        listing.rows = []
        let dana = SignOutNotice(account: try AccountKey(String(repeating: "d", count: 32)), user: try UserId("@dana:example.org"), kind: .gaveUp)
        let listed = Mutex<[SignOutNotice]>([dana])
        let pressed = Mutex<[SignOutNoticeKind]>([])
        var process = SettingsOpenersCompositionTests.parts(parts, listing: listing)
        process.signOutNotices = { listed.withLock { $0 } }
        process.signOutNoticeAction = { account, kind in
            pressed.withLock { $0.append(kind) }
            listed.withLock { notices in notices.removeAll { $0.account == account } }
        }
        open.window.processParts = process

        // Act
        open.window.perform(.settings)
        let model = try #require(open.window.settings?.model)
        await open.scene.settle { model.signOutNotices == [dana] }
        let accountsShown = model.accounts
        model.pressSignOutNotice(dana.account, kind: dana.kind)
        await open.scene.settle { model.signOutNotices.isEmpty }
        await open.close()

        // Assert
        #expect(accountsShown.isEmpty)
        #expect(pressed.withLock { $0 } == [.gaveUp])
        #expect(model.signOutNotices.isEmpty)
    }
}
