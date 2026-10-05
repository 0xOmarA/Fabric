import FabricTestScratchTesting
import Foundation
import Testing

/// How `SkeletonMeasurement` reads a `footprint` report (W0-11), checked on synthetic reports outside the opt-in
/// suite so a report the check cannot measure is refused instead of measuring zero and passing the 3 MB bound.
@Suite(.scratchDirectory) struct FootprintReportTests {
    /// The attributed figure adds `dirty` and `swapped` of every WebRTC and UI framework category and nothing of
    /// AppKit or the heap, which the headless role pays for anyway.
    @Test func attributedDirtyBytesSumsDirtyAndSwappedOfOnlyTheAttributedImages() throws {
        // Arrange
        let report = try Self.report(categories: [
            "__DATA /Fabric/WebRTC.framework/Versions/A/WebRTC": ["dirty": 4096, "swapped": 1024],
            "__DATA /System/Library/Frameworks/SwiftUI.framework/Versions/A/SwiftUI": ["dirty": 8192, "swapped": 0],
            "__DATA /System/Library/Frameworks/AppKit.framework/Versions/C/AppKit": ["dirty": 65536, "swapped": 0],
            "Malloc Small": ["dirty": 131072, "swapped": 0],
        ])

        // Act
        let measurement = try SkeletonMeasurement(report: report)
        let attributed = try measurement.attributedDirtyBytes()

        // Assert
        #expect(attributed == 13312)
        #expect(measurement.footprintBytes == 1_000_000)
        #expect(measurement.webRTCMapping == .mapped)
    }

    /// An attributed category whose `dirty` value is missing would otherwise count as zero bytes, so the report
    /// is refused as unreadable.
    @Test func attributedCategoryWithoutNumericDirtyValueIsRefused() throws {
        // Arrange
        let report = try Self.report(categories: [
            "__DATA /Fabric/WebRTC.framework/Versions/A/WebRTC": ["resident": 4096, "swapped": 0]
        ])

        // Act
        let error = #expect(throws: PlatformCheckError.self) { try SkeletonMeasurement(report: report) }

        // Assert
        #expect(error?.description.contains("has no numeric dirty and swapped values") == true)
    }

    /// An attributed category whose `swapped` value is not a number is refused as well.
    @Test func attributedCategoryWithNonNumericSwappedValueIsRefused() throws {
        // Arrange
        let report = try Self.report(categories: [
            "__DATA /System/Library/Frameworks/AVKit.framework/Versions/A/AVKit": ["dirty": 4096, "swapped": "0"]
        ])

        // Act
        let error = #expect(throws: PlatformCheckError.self) { try SkeletonMeasurement(report: report) }

        // Assert
        #expect(error?.description.contains("has no numeric dirty and swapped values") == true)
    }

    /// A report with no category of WebRTC or the UI frameworks still yields the footprint, but its attributed
    /// figure is refused rather than read as zero bytes.
    @Test func reportWithoutAttributedCategoriesRefusesTheAttributedFigure() throws {
        // Arrange
        let report = try Self.report(categories: [
            "__DATA /System/Library/Frameworks/AppKit.framework/Versions/C/AppKit": ["dirty": 65536, "swapped": 0]
        ])
        let measurement = try SkeletonMeasurement(report: report)

        // Act
        let error = #expect(throws: PlatformCheckError.self) { try measurement.attributedDirtyBytes() }

        // Assert
        #expect(error?.description.contains("has no category of WebRTC or the UI frameworks") == true)
        #expect(measurement.footprintBytes == 1_000_000)
        #expect(measurement.webRTCMapping == .notMapped)
    }

    /// Writes a one-process report in the shape of `footprint -j … -v -f bytes` with a footprint of 1,000,000
    /// bytes and the given categories.
    private static func report(categories: [String: [String: Any]]) throws -> URL {
        let object: [String: Any] = ["processes": [["name": "skeleton", "footprint": 1_000_000, "categories": categories]]]
        let url = try Repository.scratchFolder(named: "footprint-report").appending(path: "footprint.json")
        try JSONSerialization.data(withJSONObject: object).write(to: url)
        return url
    }
}
