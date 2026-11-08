import AppKit
import FabricAccount
import FabricCore
import FabricPresentation
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import SwiftUI
import Testing

/// Settings' sheets in Slack's dialog idiom (3.24.2): Change Password with its fields, with the strength line under New
/// Password, and its "Your password was changed." ending, light and dark.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct SettingsSheetRenders {
    /// The Change Password sheet's three states, in both appearances.
    @Test func changePasswordSheetRendersEachState() throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "settings-sheets")
        let account = SettingsAccount(key: try AccountKey(String(repeating: "a", count: 32)), userId: try UserId("@noor:example.org"), displayName: nil, access: .member)
        let facts = AccountFormFacts(
            account: account, server: "example.org", displayName: "Noor Haddad", nameEditable: true, showOnline: true, shareTimeZone: nil, contacts: nil,
            password: .change, signOut: true, createAccount: false, signOutAll: false, deactivate: false)
        let states: [(String, PasswordSheetState?)] = [
            ("change-password", nil),
            ("change-password-weak", .editing(newPassword: AccountFormCopy.passwordNeeds(["Add a number and a symbol."]), other: nil)),
            ("change-password-changed", .changed),
        ]
        var written: [URL] = []

        // Act
        for (state, sheet) in states {
            for appearance in [FabricTestHarness.DesignAppearance.light, .dark] {
                let model = AccountFormModel(facts: facts) { _ in }
                model.showPasswordSheet(sheet)
                let host = NSHostingController(rootView: ChangePasswordSheet(model: model))
                let window = FormsRenderFixtures.sheetWindow(host)
                window.appearance = NSAppearance(named: appearance == .light ? .aqua : .darkAqua)
                let key = try RenderKey(surface: "s24-sheets", state: state, appearance: appearance)
                written.append(try WindowRenderer.render(window, RenderRequest(key: key), into: folder).png)
            }
        }

        // Assert
        #expect(written.count == states.count * 2)
        #expect(written.allSatisfy { FileManager.default.fileExists(atPath: $0.path(percentEncoded: false)) })
    }
}
