// swift-tools-version: 6.0
// Records the Swift Testing event stream that scripts/test-report.py reads (Fixtures/events/README.md). Two test
// targets, so the stream of a run over several bundles is recorded too.
import PackageDescription

let package = Package(
    name: "StreamRecorder",
    platforms: [.macOS(.v15)],
    targets: [
        .testTarget(name: "RecorderAlphaTests", path: "Alpha"),
        .testTarget(name: "RecorderBetaTests", path: "Beta"),
    ]
)
