import Foundation

/// The W0-11 skeleton executables (PN 0.3, 1.2.5): compiled from `Fixtures/Skeleton`, started in activation
/// policy `.prohibited`, and measured with `footprint`.
enum Skeleton {
    /// Which skeleton to build.
    enum Variant: String, CaseIterable {
        /// WebRTC and every UI framework the app links (AppKit, SwiftUI, AVFoundation, AVKit, QuickLookUI,
        /// CoreImage, ScreenCaptureKit), mapped and never used.
        case linked = "Linked"
        /// AppKit only, which the headless role needs anyway.
        case baseline = "Baseline"
    }

    /// The images whose dirty memory counts as "attributed to WebRTC and the UI frameworks" (AppKit excluded,
    /// because the headless role uses it).
    static let attributedImages = [
        "/WebRTC.framework/", "/SwiftUI.framework/", "/SwiftUICore.framework/", "/AVKit.framework/",
        "/AVKitCore.framework/", "/_AVKit_SwiftUI.framework/", "/QuickLookUI.framework/", "/AVFoundation.framework/",
        "/CoreImage.framework/", "/ScreenCaptureKit.framework/",
    ]

    /// The WebRTC slice the `Fabric` executable links (backbone 1.4).
    static let webRTCSlice = Repository.root.appending(path: ".tools/vendor/WebRTC.xcframework/macos-x86_64_arm64")

    /// Compiles one variant into a scratch folder and returns the executable.
    static func build(_ variant: Variant) throws(PlatformCheckError) -> URL {
        let output = try Repository.scratchDirectory().appending(path: "skeleton-\(variant.rawValue.lowercased())")
        let source = Repository.skeletonFixtures.appending(path: "\(variant.rawValue)/main.swift")
        let linking: [String] = switch variant {
        case .linked:
            [
                "-F", webRTCSlice.path(), "-framework", "WebRTC", "-Xlinker", "-rpath", "-Xlinker", webRTCSlice.path(),
                "-framework", "AVFoundation", "-framework", "AVKit", "-framework", "CoreImage", "-framework",
                "QuickLookUI", "-framework", "ScreenCaptureKit", "-framework", "SwiftUI",
            ]
        case .baseline:
            []
        }
        try Processes.tool("/usr/bin/xcrun", ["swiftc", "-O", "-o", output.path(), source.path()] + linking)
        return output
    }

    /// Starts `executable`, lets it settle idle for three seconds, measures it and stops it.
    static func measure(_ executable: URL) async throws(PlatformCheckError) -> SkeletonMeasurement {
        let process = Process()
        process.executableURL = executable
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            throw .processFailed("cannot start \(executable.path()): \(error)")
        }
        defer { process.terminate() }
        try? await Task.sleep(for: .seconds(3))
        let report = try Repository.scratchDirectory().appending(path: "footprint.json")
        try Processes.tool(
            "/usr/bin/footprint", ["-j", report.path(), "-v", "-f", "bytes", String(process.processIdentifier)])
        return try SkeletonMeasurement(report: report)
    }
}

/// What `footprint` reported for one skeleton process.
struct SkeletonMeasurement {
    /// The physical footprint in bytes.
    let footprintBytes: Int64
    /// Dirty plus compressed bytes of the regions of `Skeleton.attributedImages`.
    let attributedDirtyBytes: Int64
    /// Whether any region of `WebRTC.framework` was mapped, which proves the framework was loaded at all, so a
    /// small attributed figure cannot come from a skeleton that never linked WebRTC.
    let webRTCMapping: WebRTCMapping

    /// Reads a `footprint -j … -v -f bytes` report of one process.
    init(report: URL) throws(PlatformCheckError) {
        do {
            let object = try JSONSerialization.jsonObject(with: Data(contentsOf: report))
            guard let process = ((object as? [String: Any])?["processes"] as? [[String: Any]])?.first,
                let footprint = process["footprint"] as? Int64,
                let categories = process["categories"] as? [String: [String: Any]]
            else {
                throw PlatformCheckError.fileFailed("unexpected footprint report shape")
            }
            let attributed = categories.filter { entry in Skeleton.attributedImages.contains { entry.key.contains($0) } }
            footprintBytes = footprint
            attributedDirtyBytes = attributed.values.reduce(0) { total, values in
                total + ((values["dirty"] as? Int64) ?? 0) + ((values["swapped"] as? Int64) ?? 0)
            }
            webRTCMapping = categories.keys.contains { $0.contains("/WebRTC.framework/") } ? .mapped : .notMapped
        } catch let error as PlatformCheckError {
            throw error
        } catch {
            throw .fileFailed("cannot read the footprint report: \(error)")
        }
    }
}

/// Whether a measured process had `WebRTC.framework` mapped, an enum rather than a flag (backbone 0.2) so the
/// footprint check states which case it expects of each skeleton.
enum WebRTCMapping: Equatable {
    /// At least one region of `WebRTC.framework` appeared in the footprint report.
    case mapped
    /// No region of `WebRTC.framework` appeared in the footprint report.
    case notMapped
}
