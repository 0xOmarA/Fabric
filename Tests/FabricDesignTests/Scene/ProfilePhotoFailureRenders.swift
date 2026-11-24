import AppKit
import FabricCore
import FabricPresentation
import FabricTestHarness
@testable import FabricUI
import SwiftUI
import Testing

/// A profile photo failure is a full-width line under the name and photo, not a word ladder in the 64 pt photo column
/// (C-288).
@MainActor
@Suite
struct ProfilePhotoFailureRenders {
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
