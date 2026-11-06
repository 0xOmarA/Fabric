import Foundation

/// The W0-11 skeleton executables (PN 0.3, 1.2.5): compiled from `Fixtures/Skeleton`, started in activation
/// policy `.prohibited`, and read by the reading the report check passes (`SkeletonFootprintReportTests`), so the
/// tool that inspects the process lives in the report file, which never gates on its figures.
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
        let output = try Repository.scratchFolder(named: "skeleton").appending(path: "skeleton-\(variant.rawValue.lowercased())")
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

    /// Starts `executable`, lets it settle idle for three seconds, takes `reading` of its process identifier and
    /// stops it; the reading is the caller's, so this launcher names no measuring tool.
    static func measure<Measurement>(
        _ executable: URL, reading: (Int32) throws(PlatformCheckError) -> Measurement
    ) async throws(PlatformCheckError) -> Measurement {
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
        return try reading(process.processIdentifier)
    }
}
