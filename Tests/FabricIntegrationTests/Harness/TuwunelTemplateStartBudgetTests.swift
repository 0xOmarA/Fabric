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
    /// the start of one instance from that template (clone, launch, listening line, `/versions`). The slots and
    /// the instance go back whether the start or the request succeeds or throws (`HarnessPool.withEverySlot`,
    /// `TuwunelInstance.withInstance`), so a failed measurement never leaves the later Budget tests without slots.
    @Test func tuwunelStartsFromTemplateUnderOneSecond() async throws {
        // Arrange
        let variant = InstanceVariant(suite: "template-timing")
        try await TuwunelInstance.prepareTemplate(for: variant)
        let clock = ContinuousClock()

        // Act
        let start = try await HarnessPool.shared.withEverySlot { slot throws(InstanceRunFailure<HarnessFailure>) -> TemplateStart in
            let begin = clock.now
            return try await TuwunelInstance.withInstance(variant, using: slot) { instance throws(HarnessFailure) -> TemplateStart in
                let elapsed = clock.now - begin
                let versions = try await instance.request(RawAdminRequest(method: .get, path: "/_matrix/client/versions"), as: nil)
                return TemplateStart(elapsed: elapsed, versionsStatus: versions.status)
            }
        }

        // Assert
        #expect(start.elapsed < .seconds(1), "started in \(start.elapsed)")
        #expect(start.versionsStatus == 200)
    }
}

/// One timed start from the template.
private struct TemplateStart: Sendable {
    /// From the call of `start` until the instance answered `/versions` and was handed to the body.
    let elapsed: Duration
    /// The status of the body's own `/versions` request.
    let versionsStatus: Int
}
