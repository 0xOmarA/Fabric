import FabricTestHarness
import Foundation
import Testing

/// The render matrix of DESIGN.md 5.3 against the spec it renders.
@Suite
struct RenderMatrixTests {
    /// Every row of every state table in section 3 has a render key in set A, and every key of set A names a row: the
    /// tables read from DESIGN.md equal set A's catalogue table by table and row by row, and each state is a valid key
    /// in light and dark. The tables are the 22 whose rows are states a surface draws. How many rows they hold is not
    /// written here: the comparison above already fails on a row without a key and a key without a row, and a typed
    /// total made two branches that each added a row merge into a number that was wrong for both.
    @Test func renderMatrixCoversEveryStateTable() throws {
        // Arrange
        let design = try String(contentsOf: DesignRepository.root.appending(path: "docs/design/DESIGN.md"), encoding: .utf8)

        // Act
        let tables = StateTableReader.tables(inDesign: design)

        // Assert
        #expect(tables.map(\.section) == SetAStates.tables.map(\.section))
        for (read, listed) in zip(tables, SetAStates.tables) {
            #expect(Set(read.states).subtracting(listed.states).sorted() == [], "rows of \(read.section) without a key in set A")
            #expect(Set(listed.states).subtracting(read.states).sorted() == [], "keys of set A naming no row of \(listed.section)")
        }
        let keys = try SetAStates.tables.flatMap { table in
            try RenderSet.a.appearances.flatMap { try SetAStates.keys(of: table, appearance: $0) }
        }
        #expect(keys.count == 2 * SetAStates.tables.map(\.states.count).reduce(0, +))
        #expect(Set(keys).count == keys.count)
        #expect(SetAStates.tables.count == 22)
    }
}
