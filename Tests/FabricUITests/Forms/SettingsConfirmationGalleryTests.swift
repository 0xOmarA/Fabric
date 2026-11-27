import AppKit
import FabricCore
import FabricPresentation
import Testing

@testable import FabricUI

/// Both Settings confirmations use the same C68 prompt and safe default.
@MainActor
struct SettingsConfirmationGalleryTests {
    /// The two destructive actions keep their names, role and keyboard policy across the window's appearances, Cancel
    /// leading as in every question of the app (B-78).
    @Test(arguments: [NSAppearance.Name.aqua, .darkAqua, .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua])
    func destructiveSettingsConfirmationsKeepCancelAsTheDefault(appearance: NSAppearance.Name) throws {
        // Arrange
        let file = StorageSettingsModelTests.first
        let device = try DeviceId("LAPTOP7")
        let session = DeviceSession(id: device, name: UserText("Travel Laptop"), lastSeen: nil, isCurrent: false)
        let questions = [StorageCopy.removalQuestion(file), SessionsCopy.signOutQuestion([device], in: [session])]
        var replies: [Bool] = []

        // Act
        let prompts = try questions.map { question in
            let host = PromptSheet(question: question)
            host.onEnd = { replies.append($0 == .alertFirstButtonReturn) }
            let window = SheetPointerTests.laidOut(host.window)
            window.appearance = NSAppearance(named: appearance)
            let outcome = try #require(host.confirmButton)
            let cancel = try #require(host.cancelButton)
            let result = (name: outcome.title, style: outcome.style, actionKey: outcome.keyEquivalent, cancelKey: cancel.keyEquivalent,
                          actionX: outcome.convert(outcome.bounds, to: nil).minX, cancelX: cancel.convert(cancel.bounds, to: nil).minX)
            cancel.performClick(nil)
            outcome.performClick(nil)
            window.close()
            return result
        }

        // Assert
        #expect(prompts.map(\.name) == ["Remove Damaged Interface Data", "Sign Out"])
        #expect(prompts.allSatisfy { $0.style == .destructive && $0.actionKey.isEmpty && $0.cancelKey == "\r" })
        #expect(prompts.allSatisfy { $0.cancelX < $0.actionX })
        #expect(replies == [false, true, false, true])
        #expect(questions.first?.detail.contains(file.name) == true)
        #expect(questions.last?.detail.contains(device.rawValue) == true)
    }
}
