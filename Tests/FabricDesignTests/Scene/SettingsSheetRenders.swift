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
            ("change-password-weak", .editing(newPassword: AccountFormCopy.passwordNeeds(["a number", "a symbol"]), other: nil)),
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

    /// Settings' failure lines, light and dark (3.24.14's render sets): the failed writes of the name, Show when I'm
    /// online and the Status field under their rows; the failed block and unblock under the Blocked people card; and the
    /// encryption card whose overview could not be read, with Try Again in place of its rows.
    @Test func failureLinesRenderInBothAppearances() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "settings-failures")
        let account = SettingsAccount(key: try AccountKey(String(repeating: "a", count: 32)), userId: try UserId("@noor:example.org"), displayName: nil, access: .member)
        let failures: [(String, AccountFormFailure)] = [
            ("name-write-failed", AccountFormFailure(row: .name, sentence: AccountFormCopy.nameFailed, retry: .setName("Noor H"), attempt: 1)),
            ("show-online-write-failed", AccountFormFailure(row: .showOnline, sentence: AccountFormCopy.showOnlineFailed, retry: .showOnline(false), attempt: 1)),
            ("status-write-failed", AccountFormFailure(row: .status, sentence: AccountFormCopy.statusFailed, retry: .setStatus("In a meeting"), attempt: 1)),
        ]
        let people = [BlockedPerson(userId: "@ben:example.org", name: "Ben Ortiz")]
        let privacy: [(String, BlockFailure?, EncryptionRead)] = [
            ("block-failed", BlockFailure(sentence: PrivacyCopy.blockFailed("@sam:example.org"), retry: .block("@sam:example.org")), .loading),
            ("unblock-failed", BlockFailure(sentence: PrivacyCopy.unblockFailed("@ben:example.org"), retry: .unblock("@ben:example.org")), .loading),
            ("encryption-read-failed", nil, .failed),
        ]
        var written: [(URL, String)] = []

        // Act
        for appearance in [FabricTestHarness.DesignAppearance.light, .dark] {
            for (state, failure) in failures {
                let facts = AccountFormFacts(
                    account: account, server: "example.org", displayName: "Noor Haddad", nameEditable: true, showOnline: true, shareTimeZone: nil,
                    contacts: nil, password: nil, signOut: false, createAccount: false, signOutAll: false, deactivate: false, status: "", failure: failure)
                let view = FailurePane { SettingsPaneViews.accountInformation(AccountFormModel(facts: facts) { _ in }) }
                written.append((try SecurityRender.render(view, surface: "s24-failures", state: state, appearance: appearance, into: folder).png, failure.sentence))
            }
            for (state, failure, read) in privacy {
                let facts = PrivacyFacts(
                    account: account, server: "example.org", allowInvitations: nil, blocked: .listed(people), blockFailure: failure, sharingPolicy: nil)
                let model = PrivacyPaneModel(facts: facts, security: nil, securityActions: nil, encryptionRead: read) { _ in }
                let view = FailurePane { SettingsPaneViews.privacy(model, settings: SettingsModel(), chooser: PanelFileChooser()) }
                written.append((try SecurityRender.render(view, surface: "s24-failures", state: state, appearance: appearance, into: folder).png, failure?.sentence ?? PrivacyCopy.encryptionUnreadable))
            }
        }

        // Assert
        #expect(written.count == (failures.count + privacy.count) * 2)
        for (png, sentence) in written {
            let lines = try await RenderedWords.lines(in: png)
            #expect(RenderedWords.contains(String(sentence.prefix(24)), in: lines), "\(sentence) not read in \(png.lastPathComponent): \(lines)")
        }
    }
}

/// A pane's rows as Settings' content column draws them: the 496 pt measure with its 32 pt insets on `cardBackground`.
private struct FailurePane<Content: View>: View {
    /// The rows.
    let content: Content

    /// The rows of `content`.
    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    /// The column.
    var body: some View {
        content.frame(width: PreferencesRows.measure, alignment: .leading).padding(.horizontal, 32).padding(.vertical, 24)
            .background(Color(nsColor: FabricColor.color(.fixed(.cardBackground))))
    }
}
