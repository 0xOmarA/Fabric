@testable import FabricHostKit
import FabricStore
import Testing

/// The host's `ui.sqlite` module set creates on a fresh file, its statements in their written order (the other sets:
/// `EveryModuleSetCreatesTests` in FabricRuntimeTests).
struct HostModuleSetCreatesTests {
    /// The set creates its module at its current version. Fails if the module lists a statement before one it
    /// depends on.
    @Test func hostSetCreatesItsModuleInWrittenOrder() throws {
        // Arrange
        let set = try HostUIState.modules

        // Act
        let records = try set.createOnAFreshFile().map(\.module)

        // Assert
        #expect(Set(records) == Set(set.moduleIDs) && records.count == set.moduleIDs.count, "\(records)")
    }
}
