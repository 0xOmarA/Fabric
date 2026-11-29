import AppKit
@testable import FabricAppRole
import FabricCore
import FabricPlatform
import FabricPresentation
import FabricSync
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// An unreadable message's fixes and the foot's reminders through the production window (the lead's decision of
/// 2026-11-18: a control of one name does one thing wherever it stands): Restore from Recovery Key…, Import Keys… and Set
/// Up Recovery… open their sheet over the main window they were pressed in, from the conversation's line or Why? and
/// from the foot alike, and never send the person to Settings to press it again. While another form is up, the window
/// says so and opens nothing over it.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct UnreadableFixSheetsCompositionTests {
    /// Each fix and the sheet it opens.
    nonisolated static let fixes: [(TimelineRowAction, EncryptionSheet)] = [
        (.restoreFromRecoveryKey, .enterRecovery), (.importKeys, .importKeys), (.setUpRecovery, .setUpRecovery),
    ]

    /// Whether the window's form is the encryption sheet `sheet` on the main window itself.
    static func shows(_ sheet: EncryptionSheet, in window: MainWindowController) -> Bool {
        guard let form = window.form, case .encryption(let shown) = form.kind else {
            return false
        }
        return shown == sheet && form.parent === window.window
    }

    /// A fix pressed in the conversation (its line under the newest message from before this Mac, or Why?'s button, both
    /// carry the fix's own row action) opens its sheet over the main window; Settings stays closed.
    @Test(arguments: [0, 1, 2])
    func aConversationsFixOpensItsSheetOverTheWindow(_ index: Int) async throws {
        // Arrange
        let (action, sheet) = Self.fixes[index]
        let open = try await OpenWindow.launch(rooms: 1, messages: 1)
        await open.waitUntilOwned()
        try await open.showRoomWithRows(open.rooms[0])
        let key = TimelineKey(account: open.account.key, room: open.rooms[0], thread: .main)
        let item = try #require(open.window.timeline.displayed.first)

        // Act
        open.window.pane.perform(action, on: item, in: key)
        await open.scene.settle { Self.shows(sheet, in: open.window) }
        let shown = Self.shows(sheet, in: open.window)
        let settings = open.window.settings
        await open.close()

        // Assert
        #expect(shown, "\(action) did not open \(sheet) over the main window")
        #expect(settings == nil, "\(action) sent the person to Settings")
    }

    /// The foot's Restore from Recovery Key… and Set Up Recovery… open the same sheets over the main window.
    @Test func theFootsRemindersOpenTheSameSheets() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        await open.waitUntilOwned()
        let actions = try #require(open.composition.bannerActions)

        // Act
        actions.perform(.restoreFromRecoveryKey)
        await open.scene.settle { Self.shows(.enterRecovery, in: open.window) }
        let restore = Self.shows(.enterRecovery, in: open.window)
        open.window.closeForm()
        actions.perform(.setUpRecovery)
        await open.scene.settle { Self.shows(.setUpRecovery, in: open.window) }
        let setUp = Self.shows(.setUpRecovery, in: open.window)
        let settings = open.window.settings
        await open.close()

        // Assert
        #expect(restore)
        #expect(setUp)
        #expect(settings == nil)
    }

    /// Set Up Recovery… from the foot, once its Continue started the action, shows the action's progress and result (the
    /// new recovery key) in a sheet over the same window; Settings stays closed (C-429: the key appeared mid-page in a
    /// separate Privacy & Security window, the main window giving up its keyboard). The foot's reminder that the key is
    /// not saved waits while that sheet shows the key and I Saved It, and comes back once the sheet is gone (N28M-23).
    @Test func setUpRecoveryFromTheFootEndsOverTheSameWindow() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        await open.waitUntilOwned()
        let actions = try #require(open.composition.bannerActions)
        actions.perform(.setUpRecovery)
        await open.scene.settle { Self.shows(.setUpRecovery, in: open.window) }
        let sheet = try #require(open.window.form?.window)
        AssistiveClient.announce()
        defer { AssistiveClient.withdraw() }
        _ = await SwiftUIFormsAccessibilityTests.treesBuilt(in: sheet)

        // Act
        let pressed = SwiftUIFormsAccessibilityTests.find(in: sheet) { $0.role == "AXButton" && $0.label == SecurityCopy.confirm }?.perform("AXPress") ?? false
        await open.scene.settle { if case .encryptionProgress? = open.window.form?.kind { true } else { false } }
        let form = open.window.form
        let settings = open.window.settings
        let health = try #require(open.window.session?.health)
        let heldWhileShown = health.encryptionSheetShows
        open.window.closeForm()
        let heldAfterClose = health.encryptionSheetShows
        await open.close()

        // Assert
        #expect(pressed)
        guard case .encryptionProgress? = form?.kind else {
            Issue.record("no progress sheet followed Continue: \(String(describing: form?.kind))")
            return
        }
        #expect(form?.parent === open.window.window)
        #expect(settings == nil, "Set Up Recovery's result was sent to Settings")
        #expect(heldWhileShown)
        #expect(!heldAfterClose)
    }

    /// With New Group or Room's form up, Import Keys… opens nothing over it, which would replace it, and the window says so.
    @Test func aFixWithAnotherFormUpSaysSoInTheWindow() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, messages: 1)
        await open.waitUntilOwned()
        try await open.showRoomWithRows(open.rooms[0])
        let key = TimelineKey(account: open.account.key, room: open.rooms[0], thread: .main)
        let item = try #require(open.window.timeline.displayed.first)
        open.window.perform(.newRoom)
        await open.scene.settle { if case .createRoom? = open.window.form?.kind { true } else { false } }

        // Act
        open.window.pane.perform(.importKeys, on: item, in: key)
        await open.scene.settle { !open.scene.prompts.informations.isEmpty }
        let said = open.scene.prompts.informations
        let kept = open.window.form?.kind
        await open.close()

        // Assert
        #expect(said == ["Finish or close the window that is open, then try again."])
        guard case .createRoom? = kept else {
            Issue.record("the open form was replaced: \(String(describing: kept))")
            return
        }
    }
}
