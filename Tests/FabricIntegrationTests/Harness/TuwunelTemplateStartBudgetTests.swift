import Foundation
import Testing

import FabricCore
import FabricJSON
import FabricTestHarness

/// The template-start budget of PLAN W0.5 (run by `scripts/test.sh bench`, release build, no parallel tests): an
/// instance cloned from a prepared template answers within one second. It is a wall-clock budget for a quiet machine,
/// so it lives in a Budget suite that `integration` leaves to `bench` (PLAN section 0); `TuwunelInstanceTests` keeps
/// the functional check that such an instance starts and answers.
struct TuwunelTemplateStartBudgetTests {
    /// Builds the run's template first, then holds every pool slot so no other test starts a server, and times
    /// the start of one instance from that template (clone, launch, listening line, `/versions`).
    @Test func tuwunelStartsFromTemplateUnderOneSecond() async throws {
        // Arrange
        let variant = InstanceVariant(suite: "template-timing")
        try await TuwunelInstance.prepareTemplate(for: variant)
        let slots = await HarnessPool.shared.acquireAll()
        let clock = ContinuousClock()

        // Act
        let begin = clock.now
        let instance = try await TuwunelInstance.start(variant, using: slots[0])
        let elapsed = clock.now - begin
        let versions = try await instance.request(
            RawAdminRequest(method: .get, path: "/_matrix/client/versions"), as: nil)
        await instance.stop()
        for slot in slots.dropFirst() {
            await slot.release()
        }

        // Assert
        #expect(elapsed < .seconds(1), "started in \(elapsed)")
        #expect(versions.status == 200)
    }
}
