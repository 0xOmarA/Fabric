import AppKit
import FabricAppRole
import FabricComponents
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

    /// Sign Out puts Cancel first, as every question of the app does (Delete message, Block), and Cancel stays the
    /// Return key's safe default (B-78); its red Sign Out takes the account departures' shared width, so Cancel stands
    /// where Sign Out of All Devices' consent puts its own.
    @Test func signOutLeadsWithCancelAsTheDefault() {
        // Arrange
        let signOut = AppCopy.signOutQuestion("@ada:example.org", risk: nil)
        let plain = Confirmation(message: "Leave?", detail: "", confirmTitle: "Leave")
        var answers: [NSApplication.ModalResponse] = []

        // Act
        let destructive = SheetPrompts.sheet(asking: signOut)
        let ordinary = SheetPrompts.sheet(asking: plain)
        destructive.onEnd = { answers.append($0) }
        destructive.cancelButton?.performClick(nil)
        destructive.view.cancelOperation(nil)

        // Assert
        #expect(destructive.buttons.map(\.title) == ["Cancel", "Sign Out"])
        #expect(destructive.buttons.map(\.style) == [.outlined, .destructive])
        #expect(signOut.confirmSpan == .accountDeparture)
        #expect(destructive.confirmButton?.keyEquivalent.isEmpty == true)
        #expect(destructive.cancelButton?.keyEquivalent == "\r")
        #expect(answers == [.cancel, .cancel])
        #expect(ordinary.buttons.map(\.style) == [.outlined, .green])
        #expect(ordinary.confirmButton?.keyEquivalent == "\r")
    }

    /// What waits to be sent comes first, with its count in words that agree with it; a count that could not be read
    /// says so and is never read as nothing waiting; nothing waiting adds nothing (H-2).
    @Test func signOutQuestionSaysWhatItDiscardsFromTheQueue() {
        // Arrange
        let user = "@ada:example.org"

        // Act
        let none = AppCopy.signOutQuestion(user, risk: nil, unsent: .counted(0))
        let one = AppCopy.signOutQuestion(user, risk: nil, unsent: .counted(1))
        let three = AppCopy.signOutQuestion(user, risk: nil, unsent: .counted(3))
        let unread = AppCopy.signOutQuestion(user, risk: nil, unsent: .unreadable)

        // Assert
        #expect(none == AppCopy.signOutQuestion(user, risk: nil))
        #expect(none.detail.hasPrefix("This Mac's conversations"))
        #expect(one.detail.hasPrefix("1 message hasn't been sent yet. Signing out discards it. This Mac's conversations"))
        #expect(three.detail.hasPrefix("3 messages haven't been sent yet. Signing out discards them. This Mac's conversations"))
        #expect(unread.detail.hasPrefix("Fabric couldn't check whether any messages are still waiting to be sent."))
        #expect([one, three, unread].allSatisfy { $0.detail.contains("Fabric couldn't check whether your message keys are backed up.") })
        #expect(UnsentSends.counted(2).exceeds(.counted(1)) && !UnsentSends.counted(1).exceeds(.counted(2)))
        #expect(UnsentSends.unreadable.exceeds(.counted(0)) && !UnsentSends.counted(9).exceeds(.unreadable))
    }

    /// Sign Out of All Devices? warns about message keys when this Mac holds keys no trusted backup has, and also when the
    /// backup's state could not be read: not knowing is not "safe" (Y-38). Only keys known to be backed up, or none, give
    /// no warning. Sign Out… says the same sentence when it could not read the state.
    @Test func signOutOfAllDevicesWarnsWhenTheBackupCouldNotBeRead() {
        // Arrange
        let unread = "Fabric couldn't check whether your message keys are backed up. If they are not, you will lose access to your encrypted messages."

        // Act
        let unknown = AppCopy.signOutEverywhereKeys(nil)
        let atRisk = AppCopy.signOutEverywhereKeys(SignOutRisk(keysAtRisk: 2, trustedBackup: false))
        let safe = AppCopy.signOutEverywhereKeys(SignOutRisk(keysAtRisk: 0, trustedBackup: true))
        let none = AppCopy.signOutEverywhereKeys(SignOutRisk(keysAtRisk: 0, trustedBackup: false))
        let plain = AppCopy.signOutQuestion("@ada:example.org", risk: nil)

        // Assert
        #expect(unknown == unread)
        #expect(atRisk?.contains("2 message keys on this Mac aren't backed up") == true)
        #expect(safe == nil)
        #expect(none == nil)
        #expect(plain.detail.hasSuffix(unread))
    }
}
