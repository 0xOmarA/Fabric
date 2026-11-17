import FabricCore
@testable import FabricUI
import Foundation
import Testing

/// A passphrase being made is typed twice before its action may start (A10): Set Up Recovery and Change Recovery Key
/// with a passphrase, and Export Keys. A passphrase that unlocks or imports is typed once.
@MainActor
struct PassphraseTypedTwiceTests {
    /// Each sheet that makes a passphrase starts nothing while the two fields differ, and starts with the passphrase once
    /// they match; the mismatch is said only once the second field holds something.
    @Test func aMadePassphraseStartsOnlyWhenBothFieldsMatch() {
        // Arrange
        let file = URL(filePath: "/exported/keys.txt")
        let typed = "correct horse battery"
        let sheets: [(SecurityInputSheet, SecurityAction)] = [
            (.setUpRecovery, .setUpRecovery(.passphrase(Passphrase(typed)))),
            (.changeRecoveryKey, .changeRecoveryKey(.passphrase(Passphrase(typed)))),
            (.exportKeys, .exportKeys(destination: file, passphrase: Passphrase(typed))),
        ]

        for (sheet, expected) in sheets {
            // Act
            let differing = SecurityInputSheetView.action(of: sheet, secret: typed, repeated: "correct horse batery", older: "", randomKey: false, file: file)
            let unrepeated = SecurityInputSheetView.action(of: sheet, secret: typed, repeated: "", older: "", randomKey: false, file: file)
            let matching = SecurityInputSheetView.action(of: sheet, secret: typed, repeated: typed, older: "", randomKey: false, file: file)
            let said = SecurityInputSheetView.mismatch(of: sheet, secret: typed, repeated: "correct horse batery", randomKey: false)
            let quiet = SecurityInputSheetView.mismatch(of: sheet, secret: typed, repeated: "", randomKey: false)

            // Assert
            #expect(differing == nil, "\(sheet)")
            #expect(unrepeated == nil, "\(sheet)")
            #expect(matching == expected, "\(sheet)")
            #expect(said == SecurityCopy.passphrasesDiffer, "\(sheet)")
            #expect(quiet == nil, "\(sheet)")
        }
    }

    /// A random recovery key needs no passphrase at all, and a passphrase that unlocks recovery or imports a file is typed
    /// once.
    @Test func aPassphraseThatIsEnteredIsTypedOnce() {
        // Arrange
        let file = URL(filePath: "/exported/keys.txt")

        // Act
        let random = SecurityInputSheetView.action(of: .setUpRecovery, secret: "", repeated: "", older: "", randomKey: true, file: nil)
        let importing = SecurityInputSheetView.action(of: .importKeys, secret: "words", repeated: "", older: "", randomKey: true, file: file)
        let entering = SecurityInputSheetView.action(of: .enterRecovery, secret: "words", repeated: "", older: "", randomKey: true, file: nil)
        let quiet = SecurityInputSheetView.mismatch(of: .importKeys, secret: "words", repeated: "other", randomKey: true)

        // Assert
        #expect(random == .setUpRecovery(.randomKey))
        #expect(importing == .importKeys(source: file, passphrase: Passphrase("words")))
        #expect(entering == .enterRecovery(.passphrase(Passphrase("words"))))
        #expect(quiet == nil)
    }
}
