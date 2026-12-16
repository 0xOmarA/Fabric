import Foundation

/// A real SwiftPM build in a test's private scratch folder. Keep the run, its child processes
/// and SwiftPM's build lock separate from the package running the tooling tests.
struct PlantedPackage {
    let root: URL
    let arguments: [String]

    static func copyRunner(to root: URL) throws {
        let files = FileManager.default
        try files.createDirectory(at: root.appending(path: "scripts/lib", directoryHint: .isDirectory), withIntermediateDirectories: true)
        for name in ["test-target.sh", "lib/swift-flags.sh", "lib/run-ended.py", "lib/stall-stop.py"] {
            try files.copyItem(at: Tooling.script(name), to: root.appending(path: "scripts/\(name)"))
        }
    }

    init(_ targets: [(String, String)]) throws {
        root = try Tooling.makeScratchDirectory()
        try Self.copyRunner(to: root)
        for (name, source) in targets {
            let folder = root.appending(path: "Tests/\(name)", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try source.write(to: folder.appending(path: "Tests.swift"), atomically: true, encoding: .utf8)
        }
        let manifest = """
            // swift-tools-version: 6.0
            import PackageDescription

            let package = Package(
                name: "Planted", platforms: [.macOS(.v15)],
                targets: [\(targets.map { ".testTarget(name: \"\($0.0)\")" }.joined(separator: ", "))])

            """
        try manifest.write(to: root.appending(path: "Package.swift"), atomically: true, encoding: .utf8)
        let runner = root.appending(path: "scripts/test-target.sh").path(percentEncoded: false)
        let scratch = root.appending(path: ".build", directoryHint: .isDirectory).path(percentEncoded: false)
        arguments = [runner] + targets.map(\.0) + ["--scratch-path", scratch, "--", "--filter"]
    }

    func run(_ filter: String, environment: [String: String] = [:]) async throws -> ProcessResult {
        try await Tooling.run(URL(filePath: "/bin/bash"), arguments: arguments + [filter], environment: environment, currentDirectory: root)
    }
}
