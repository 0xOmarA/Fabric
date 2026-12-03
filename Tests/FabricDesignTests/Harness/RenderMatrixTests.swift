import FabricTestHarness
import Foundation
import Testing

/// Checks that every registered state can be rendered in each appearance.
@Suite
struct RenderMatrixTests {
    /// Each state and appearance pair has a unique render key.
    @Test func renderKeysAreCompleteAndUnique() throws {
        // Arrange
        let tables = SetAStates.tables

        // Act
        let keys = try tables.flatMap { table in
            try RenderSet.a.appearances.flatMap { try SetAStates.keys(of: table, appearance: $0) }
        }

        // Assert
        #expect(keys.count == 2 * tables.map(\.states.count).reduce(0, +))
        #expect(Set(keys).count == keys.count)
    }
}
