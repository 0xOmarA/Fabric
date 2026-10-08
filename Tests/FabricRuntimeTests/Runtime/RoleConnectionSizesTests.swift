import FabricRuntime
import FabricStore
import Testing

/// The store connection sizes of each role (DC 2.1, CR-W6-2): the test host stands in for the agent in the agent's
/// footprint budget (backbone 9.1, BB-A22, PN-S28c), so behaving as the agent it opens its stores with the agent's page
/// caches and one reader, not the host's.
struct RoleConnectionSizesTests {
    /// The app and the agent keep their own sizes; the host behaving as the agent takes the agent's, and behaving as
    /// the app keeps the host's. Before, every host connection took the host's sizes from its lease's role, so
    /// BB-A22's agent wrote through an 8 MB page cache and read through two 4 MB readers.
    @Test func hostBehavingAsTheAgentOpensItsStoresWithTheAgentsSizes() {
        // Arrange
        let roles: [RuntimeRole] = [.app, .agent, .host(.agent), .host(.app)]

        // Act
        let profiles = roles.map(\.connectionProfile)
        let readers = roles.map(\.readerCount)

        // Assert
        #expect(profiles == [.app, .agent, .agent, .host])
        #expect(readers == [.forRole(.app), .forRole(.agent), .forRole(.agent), .forRole(.host)])
        #expect(readers.map(\.value) == [4, 1, 1, 2])
    }
}
