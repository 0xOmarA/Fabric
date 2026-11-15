import FabricE2EE
import FabricUI
import Foundation
import Testing

/// What Import Keys says when it has read the whole file (the owner will import his file again once held keys land): that
/// it finished, and how many keys it imported, held and refused, always all three; those already on this Mac when there
/// were any; and each reason for a refusal that occurred, with its count.
struct ImportFinishedCopyTests {
    /// `value` as the sentences write numbers, in this Mac's region.
    func n(_ value: Int) -> String { value.formatted() }

    /// A file of the owner's size with every outcome: the sentence names each count and each reason.
    @Test func aFinishedImportNamesEveryCountAndEachReason() {
        // Arrange
        var counts = KeyImportCounts()
        counts.imported = 9_512
        counts.held = 100
        counts.alreadyHere = 30
        counts.refused.noSigningKey = 10
        counts.refused.unreadable = 8
        counts.refused.contradicting = 3
        counts.refused.invalidSigningKey = 1
        counts.refused.unsupportedAlgorithm = 1

        // Act
        let text = SecurityCopy.result(.completed(.imported(counts)))

        // Assert
        #expect(
            text
                == "Import finished: \(n(9_512)) keys imported, \(n(100)) held until a message needs them, \(n(23)) refused. \(n(30)) were already on this Mac. Refused: \(n(10)) name no signing key, \(n(8)) could not be read, \(n(3)) contradict keys this Mac holds, \(n(1)) names an invalid signing key, \(n(1)) uses an encryption Fabric does not support."
        )
    }

    /// A second import of the same file: nothing imported, held or refused, every key already here, and still the plain
    /// statement that it finished.
    @Test func aSecondImportOfTheSameFileSaysItFinishedAndTookNothing() {
        // Arrange
        var counts = KeyImportCounts()
        counts.alreadyHere = 1

        // Act
        let text = SecurityCopy.result(.completed(.imported(counts)))

        // Assert
        #expect(text == "Import finished: \(n(0)) keys imported, \(n(0)) held until a message needs them, \(n(0)) refused. \(n(1)) was already on this Mac.")
    }
}
