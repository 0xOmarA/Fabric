import FabricCore
import FabricPresentation
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// The probe a look fails a space's list read with (C-143): in a test copy (a debug build) `FABRIC_CRASH_POINTS` arms
/// `roomList.scopedRead`; an armed reach fails that read as the store would fail it, and the next reach, Try Again's,
/// passes, so a look sees the space's notice and its Try Again working on one Mac.
@Suite(.scratchDirectory)
struct ScopedReadProbeTests {
    /// Mistake: the probe never failing; every later read failing too, so Try Again could not be seen to work.
    @Test func anArmedProbeFailsOneScopedReadAndTheNextPasses() async throws {
        // Arrange
        let rule = CrashScopeRule(name: RoomListDefinition.scopedReadPoint, match: .occurrence(1), action: .fail)

        // Act
        let outcomes = await CrashPoints.withRules([rule], world: try TestScratch.newFolder(named: "probe")) { _ in
            [Self.readPasses(), Self.readPasses()]
        }

        // Assert
        #expect(outcomes == [false, true])
    }

    /// Whether one reach of the probe passed.
    static func readPasses() -> Bool {
        do {
            try RoomListDefinition.reachScopedRead()
            return true
        } catch {
            return false
        }
    }
}
