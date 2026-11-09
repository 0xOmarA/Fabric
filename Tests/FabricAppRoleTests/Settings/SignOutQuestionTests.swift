import AppKit
import FabricAppRole
import FabricPresentation
import FabricUI
import Testing

/// The question before Sign Out… (3.24.2, EI 1.11's logout confirmation): the sign-out deletes every message key this
/// Mac holds, so the question names the keys no trusted backup holds, says whether a trusted backup exists and where to
/// keep the keys first, and never claims the recovery key brings back keys no backup holds.
@MainActor
@Suite
struct SignOutQuestionTests {
    /// Keys in no backup (none usable), keys still waiting for a trusted backup, everything backed up, no keys at all,
    /// and a risk that could not be read each get their own sentence.
    @Test func signOutQuestionNamesTheKeysItLoses() {
        // Arrange
        let user = "@ada:example.org"

        // Act
        let unbacked = AppCopy.signOutQuestion(user, risk: SignOutRisk(keysAtRisk: 3, trustedBackup: false))
        let waiting = AppCopy.signOutQuestion(user, risk: SignOutRisk(keysAtRisk: 1, trustedBackup: true))
        let backedUp = AppCopy.signOutQuestion(user, risk: SignOutRisk(keysAtRisk: 0, trustedBackup: true))
        let noRecovery = AppCopy.signOutQuestion(user, risk: SignOutRisk(keysAtRisk: 0, trustedBackup: true, recoverySetUp: false))
        let noKeys = AppCopy.signOutQuestion(user, risk: SignOutRisk(keysAtRisk: 0, trustedBackup: false))
        let unread = AppCopy.signOutQuestion(user, risk: nil)

        // Assert
        #expect(unbacked.message == "Sign out of @ada:example.org?")
        #expect(unbacked.confirmTitle == "Sign Out")
        #expect(unbacked.detail.contains("This Mac has no key backup it can use, so 3 message keys on this Mac aren't backed up."))
        #expect(unbacked.detail.contains("turn on key backup or export your keys in Privacy & security"))
        #expect(waiting.detail.contains("1 message key on this Mac isn't in your key backup yet."))
        #expect(waiting.detail.contains("wait for the backup or export your keys in Privacy & security"))
        #expect(backedUp.detail.contains("Every message key is in your key backup"))
        #expect(noKeys.detail.contains("This Mac holds no message keys"))
        #expect(unread.detail.contains("Fabric couldn't check whether your message keys are backed up."))
        #expect(![unbacked, waiting, noKeys, unread].contains { $0.detail.contains("recovery key") })
        #expect(noRecovery.detail.contains("no recovery key is set up, so only another signed-in device can unlock the backup"))
        #expect(noRecovery.detail.contains("set up recovery in Privacy & security"))
        #expect([unbacked, waiting, backedUp, noRecovery, noKeys, unread].allSatisfy { $0.destructive })
    }

    /// A question's checkbox (Remove Guest Account…'s "Leave conversations") draws Slack's mark, `PrefsChoiceMark`, on and
    /// off, never the system's checkbox, and keeps its title and state for VoiceOver.
    @Test func optionCheckboxDrawsSlacksMark() throws {
        // Arrange
        let option = ConfirmationOption(title: "Leave conversations", line: "", isOn: true)

        // Act
        let box = SheetPrompts.optionBox(option)
        let off = try #require(box.image)
        let on = try #require(box.alternateImage)

        // Assert
        #expect(box.title == "Leave conversations" && box.state == .on)
        #expect(off.size == NSSize(width: PrefsChoiceMark.side, height: PrefsChoiceMark.side))
        #expect(on.size == NSSize(width: PrefsChoiceMark.side, height: PrefsChoiceMark.side))
        #expect(box.imagePosition == .imageLeading)
    }

    /// The sign-out alert's Sign Out button is marked destructive and does not take Return, so the alert that can delete
    /// message keys is never confirmed by a stray Return; Cancel keeps Escape. A question that destroys nothing keeps
    /// Return on its confirming button.
    @Test func destructiveQuestionsGiveUpReturn() {
        // Arrange
        let signOut = AppCopy.signOutQuestion("@ada:example.org", risk: nil)
        let plain = Confirmation(message: "Leave?", detail: "", confirmTitle: "Leave")

        // Act
        let destructive = SheetPrompts.alert(asking: signOut)
        let ordinary = SheetPrompts.alert(asking: plain)

        // Assert
        #expect(destructive.buttons.map(\.title) == ["Sign Out", "Cancel"])
        #expect(destructive.buttons[0].hasDestructiveAction)
        #expect(destructive.buttons[0].keyEquivalent.isEmpty)
        #expect(destructive.buttons[1].keyEquivalent == "\u{1b}")
        #expect(ordinary.buttons[0].keyEquivalent == "\r")
    }
}
