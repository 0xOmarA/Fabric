import Foundation
import Testing

extension PlatformChecks {
    /// W0-11 in wave 0 (PN 0.3, 1.2.5): the mapped-but-unused cost of WebRTC and the UI frameworks in a process
    /// shaped like the headless role, as report figures. PN-P7, idle and after a 10,000-event catch-up of the real
    /// agent role, is W11.1's.
    ///
    /// A report (docs/TESTING.md rule 3: a footprint reading never gates): the linked, baseline and attributed bytes
    /// go into the W0-11 fact record, read against the 3 MB target of PN 1.2.5 by whoever reads the record, and the
    /// check fails only on what it checks functionally, which skeleton mapped WebRTC. No `.reportRun` trait: the
    /// whole platform suite is opt-in (`scripts/test.sh platform --opt-in`).
    @Suite struct SkeletonFootprintReportTests {
        /// The skeleton linking WebRTC and the UI frameworks and the AppKit-only baseline, each idle in
        /// `.prohibited`, are read with `footprint`; their whole footprints and the linked skeleton's dirty memory in
        /// the attributed images are recorded, and only the linked skeleton has WebRTC mapped.
        /// Weaker oracle: a skeleton compiled from `Fixtures/Skeleton`, not the bundled executable, whose agent role
        /// does not exist yet; it links the same frameworks and runs no code of them, which is the property measured.
        @Test func headlessSkeletonReportsItsMappedFrameworkMemory() async throws {
            // Arrange
            let facts = try FactRecord("W0-11")
            let linked = try Skeleton.build(.linked)
            let baseline = try Skeleton.build(.baseline)

            // Act
            let linkedMeasurement = try await Skeleton.measure(linked, reading: SkeletonMeasurement.read(processIdentifier:))
            try facts.note("linkedFootprintBytes", String(linkedMeasurement.footprintBytes))
            let baselineMeasurement = try await Skeleton.measure(baseline, reading: SkeletonMeasurement.read(processIdentifier:))
            try facts.note("baselineFootprintBytes", String(baselineMeasurement.footprintBytes))
            try facts.note("attributedDirtyBytes", linkedMeasurement.attributedDirtyBytes())
            try facts.finish()

            // Assert
            #expect(linkedMeasurement.webRTCMapping == .mapped)
            #expect(baselineMeasurement.webRTCMapping == .notMapped)
        }
    }
}

/// What `footprint` reported for one skeleton process.
struct SkeletonMeasurement {
    /// The physical footprint in bytes.
    let footprintBytes: Int64
    /// Whether any region of `WebRTC.framework` was mapped, which proves the framework was loaded at all, so a
    /// small attributed figure cannot come from a skeleton that never linked WebRTC.
    let webRTCMapping: WebRTCMapping
    /// Dirty plus compressed bytes of each report category that belongs to `Skeleton.attributedImages`, one entry
    /// per category, every one read from a numeric `dirty` and `swapped` value; empty when the process mapped none
    /// of those images, which `attributedDirtyBytes()` refuses rather than reading as zero.
    private let attributedCategoryBytes: [Int64]

    /// Runs `footprint` on the process `processIdentifier` and reads its report: the reading
    /// `SkeletonFootprintReportTests` passes to `Skeleton.measure(_:reading:)`, kept in the report file so the
    /// launcher names no measuring tool.
    static func read(processIdentifier: Int32) throws(PlatformCheckError) -> SkeletonMeasurement {
        let report = try Repository.scratchFolder(named: "footprint-report").appending(path: "footprint.json")
        try Processes.tool("/usr/bin/footprint", ["-j", report.path(), "-v", "-f", "bytes", String(processIdentifier)])
        return try SkeletonMeasurement(report: report)
    }

    /// Reads a `footprint -j … -v -f bytes` report of one process.
    ///
    /// A category of `Skeleton.attributedImages` without a numeric `dirty` or `swapped` value is refused, because
    /// counting it as zero would record a W0-11 figure the report never measured.
    init(report: URL) throws(PlatformCheckError) {
        let object: Any
        do {
            object = try JSONSerialization.jsonObject(with: Data(contentsOf: report))
        } catch {
            throw .fileFailed("cannot read the footprint report: \(error)")
        }
        guard let process = ((object as? [String: Any])?["processes"] as? [[String: Any]])?.first,
            let footprint = process["footprint"] as? Int64,
            let categories = process["categories"] as? [String: [String: Any]]
        else {
            throw .fileFailed("unexpected footprint report shape")
        }
        footprintBytes = footprint
        webRTCMapping = categories.keys.contains { $0.contains("/WebRTC.framework/") } ? .mapped : .notMapped
        attributedCategoryBytes = try categories
            .filter { entry in Skeleton.attributedImages.contains { entry.key.contains($0) } }
            .map { (name, values) throws(PlatformCheckError) in
                guard let dirty = values["dirty"] as? Int64, let swapped = values["swapped"] as? Int64 else {
                    throw .fileFailed("footprint category \(name) has no numeric dirty and swapped values")
                }
                return dirty + swapped
            }
    }

    /// Dirty plus compressed bytes of the regions of `Skeleton.attributedImages`, the figure W0-11 reports against
    /// its 3 MB target.
    ///
    /// Throws when no category of those images appeared in the report: a process that mapped none of them was not
    /// the skeleton the check means to measure, and a total of zero would be recorded without measuring anything.
    /// A method rather than a stored figure, so the AppKit-only baseline, which need not map any of them, can still
    /// be measured for its footprint.
    func attributedDirtyBytes() throws(PlatformCheckError) -> Int64 {
        guard !attributedCategoryBytes.isEmpty else {
            throw .fileFailed("the footprint report has no category of WebRTC or the UI frameworks")
        }
        return attributedCategoryBytes.reduce(0, +)
    }
}

/// Whether a measured process had `WebRTC.framework` mapped, an enum rather than a flag (backbone 0.2) so the
/// report check states which case it expects of each skeleton.
enum WebRTCMapping: Equatable {
    /// At least one region of `WebRTC.framework` appeared in the footprint report.
    case mapped
    /// No region of `WebRTC.framework` appeared in the footprint report.
    case notMapped
}
