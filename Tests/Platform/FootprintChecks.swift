import Foundation
import Testing

extension PlatformChecks {
    /// W0-11 in wave 0 (PN 0.3, 1.2.5): the mapped-but-unused cost of WebRTC and the UI frameworks in a process
    /// shaped like the headless role. PN-P7, idle and after a 10,000-event catch-up of the real agent role, is
    /// W11.1's.
    @Suite struct Footprint {
        /// The skeleton linking WebRTC and the UI frameworks, idle in `.prohibited`, keeps under 3 MB of dirty
        /// memory in those images, and its whole footprint exceeds the AppKit-only baseline by less than 3 MB.
        /// Weaker oracle: a skeleton compiled from `Fixtures/Skeleton`, not the bundled executable, whose agent role
        /// does not exist yet; it links the same frameworks and runs no code of them, which is the property measured.
        @Test func skeletonHeadlessRoleKeepsMappedFrameworkDirtyMemoryUnderThreeMegabytes() async throws {
            // Arrange
            let linked = try Skeleton.build(.linked)
            let baseline = try Skeleton.build(.baseline)

            // Act
            let linkedMeasurement = try await Skeleton.measure(linked)
            let baselineMeasurement = try await Skeleton.measure(baseline)
            let attributedDirtyBytes = try linkedMeasurement.attributedDirtyBytes()
            try PlatformSuite.recordFacts(
                "W0-11",
                [
                    "linkedFootprintBytes": String(linkedMeasurement.footprintBytes),
                    "baselineFootprintBytes": String(baselineMeasurement.footprintBytes),
                    "attributedDirtyBytes": String(attributedDirtyBytes),
                ])

            // Assert
            let bound: Int64 = 3 * 1024 * 1024
            #expect(linkedMeasurement.webRTCMapping == .mapped)
            #expect(baselineMeasurement.webRTCMapping == .notMapped)
            #expect(attributedDirtyBytes < bound)
            #expect(linkedMeasurement.footprintBytes - baselineMeasurement.footprintBytes < bound)
        }
    }
}
