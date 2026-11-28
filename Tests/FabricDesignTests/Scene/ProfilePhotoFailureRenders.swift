import AppKit
import FabricCore
import FabricPresentation
import FabricTestHarness
import FabricTestScratchTesting
@testable import FabricUI
import SwiftUI
import Testing

/// A profile photo failure is a full-width line under the name and photo, not a word ladder in the 64 pt photo column
/// (C-288).
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ProfilePhotoFailureRenders {
    /// Mistake: Account information never drawn with a photo failure, an unread contact list or mixed Find Me boxes
    /// (C-290): the photo's failure runs under the 64 pt photo; a contact list that could not be read says so with Try
    /// Again; with an identity server chosen, one address found, one not and one not asked yet each box reads its own
    /// state before any code is asked for (the boxes' values are AccountInformationReadingTests', and their titles are
    /// not in the sidecar, so the line under them is read); light and dark (`account-photo-failed`, `account-contacts-failed`,
    /// `account-find-me-mixed`).
    @Test func accountInformationRendersItsFailuresAndMixedFindMe() throws {
        // Arrange
        DrawnTextReader.enable()
        let folder = try DesignRenders.folder(named: "settings")
        let account = SettingsAccount(key: try AccountKey(String(repeating: "a", count: 32)), userId: try UserId("@paper:example.org"), displayName: nil, access: .member)
        let base = AccountFormFacts(
            account: account, server: "example.org", displayName: "Paper Fox", nameEditable: true, showOnline: nil, shareTimeZone: nil, contacts: nil,
            password: nil, signOut: false, createAccount: false, signOutAll: false, deactivate: false)
        var photo = base
        photo.failures[.photo] = AccountFormFailure(row: .photo, sentence: AccountFormCopy.photoFailed, retry: nil, attempt: 1)
        var contacts = base
        contacts.contacts = .failed
        var findMe = base
        let addresses = ["paper@example.org", "fox@example.org", "+447700900123"]
        findMe.contacts = .listed(addresses, kinds: [addresses[0]: .email, addresses[1]: .email, addresses[2]: .phone])
        findMe.findMe = FindMeFacts(server: "vector.im", boxes: [addresses[0]: .checked, addresses[1]: .unchecked, addresses[2]: .unknown])
        let states: [(String, AccountFormFacts, String)] = [
            ("account-photo-failed", photo, AccountFormCopy.photoFailed),
            ("account-contacts-failed", contacts, AccountFormCopy.contactsFailed),
            ("account-find-me-mixed", findMe, "People can find you by checked addresses."),
        ]

        // Act
        var outputs: [(state: String, output: RenderOutput)] = []
        for (state, facts, _) in states {
            for appearance in RenderSet.a.appearances {
                let model = AccountFormModel(facts: facts) { _ in }
                let view = SettingsColumn(title: "Account information") { AccountInformationTab(model: model, settings: nil) }
                outputs.append((state, try SecurityRender.render(view, surface: "s24-account", state: state, appearance: appearance, into: folder)))
            }
        }

        // Assert
        #expect(outputs.count == states.count * RenderSet.a.appearances.count)
        for (state, _, phrase) in states {
            for output in outputs where output.state == state {
                let words = RenderedText.texts(in: output.output.sidecar)
                #expect(RenderedText.contains(phrase, in: words), "\(state): \(words)")
            }
        }
        for output in outputs where output.state == "account-contacts-failed" {
            #expect(RenderedText.contains(AccountFormCopy.tryAgain, in: RenderedText.texts(in: output.output.sidecar)))
        }
    }

    /// The failure's words lie on lines far wider than the photo column, below the photo.
    @Test func aPhotoFailureTakesTheWholeMeasure() throws {
        // Arrange
        DrawnTextReader.enable()
        let sentence = "Fabric couldn't change your photo. The server said the picture is larger than it accepts."
        let account = SettingsAccount(key: try AccountKey(String(repeating: "a", count: 32)), userId: try UserId("@paper:example.org"), displayName: nil, access: .member)
        var facts = AccountFormFacts(
            account: account, server: "example.org", displayName: "Paper Fox", nameEditable: true, showOnline: nil, shareTimeZone: nil, contacts: nil,
            password: nil, signOut: false, createAccount: false, signOutAll: false, deactivate: false)
        facts.failures[.photo] = AccountFormFailure(row: .photo, sentence: sentence, retry: nil, attempt: 1)
        let model = AccountFormModel(facts: facts) { _ in }

        // Act
        let (_, window) = SettingsSheetRenders.hosted(AccountInformationTab(model: model, settings: nil))
        let drawn: [SidecarDrawnText] = DrawnTextReader.texts(of: window)
        window.close()
        let failure = drawn.filter { sentence.contains($0.text) || $0.text.contains("Fabric couldn") }
        let widest = failure.map { $0.frame.width }.max() ?? 0

        // Assert
        #expect(!failure.isEmpty, "\(drawn.map { $0.text })")
        #expect(widest > 200, "\(failure)")
    }
}
