import Testing

@testable import FabricUI

/// The recovery key confirmation says when a whole group typed is not the key's last one (C-236).
@MainActor
struct RecoveryKeyGroupTests {
    /// A wrong whole group is wrong; a group still being typed and the right group are not.
    @Test func aWrongWholeGroupIsSaid() {
        // Arrange
        let key = "EsTc WjQa Rz8p 4kMb"

        // Act
        let wrong = RecoveryKeyLastGroup.isWrong("AAAA", key: key)
        let typing = RecoveryKeyLastGroup.isWrong("4kM", key: key)
        let right = RecoveryKeyLastGroup.isWrong(" 4kMb ", key: key)

        // Assert
        #expect(wrong)
        #expect(!typing)
        #expect(!right)
    }
}
