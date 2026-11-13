import FabricTestScratchTesting
import Foundation
import Testing

/// `scripts/typecheck-tests.sh` names the compile errors of test code in function bodies, the two that broke test builds
/// on 2026-11-13 (a call that throws without `try`, a switch missing a case), at their file and line, without colour
/// codes, and passes a target with none.
///
/// The check runs the tool on copies of two real test targets against the modules of the build folder this bundle was
/// built in, with `--no-build` (the outer `swift test` holds that folder's lock, so the child may run no SwiftPM there):
/// FabricCoreTests with both breaks appended to one of its files, and FabricJSONTests unchanged. Both targets depend only
/// on modules this bundle depends on too, so the folder holds them whenever this test runs.
@Suite(.scratchDirectory)
struct TypecheckToolTests {
    /// Gives the bundle this test runs from, whose build folder the tool checks against.
    private final class Anchor {}

    /// The code appended to the broken copy, one break per marked line; `line` counts from the appended text's first line.
    static let planted = """

        enum PlantedTypecheckLight { case red, green }

        func plantedTypecheckThrows() throws {}

        func plantedTypecheckMissingTry() throws {
            plantedTypecheckThrows()
        }

        func plantedTypecheckSwitch(_ light: PlantedTypecheckLight) -> Int {
            switch light {
            case .red: return 0
            }
        }

        """

    /// The broken copy names both breaks, and only them, at the planted lines; the unchanged copy passes; the run fails.
    @Test func bothPlantedBreaksAreNamedAndAnUnchangedTargetPasses() async throws {
        // Arrange
        let scratchPath = try Self.buildFolder()
        let broken = try Self.copy(target: "FabricCoreTests")
        let clean = try Self.copy(target: "FabricJSONTests")
        let file = try #require(
            FileManager.default.contentsOfDirectory(at: broken, includingPropertiesForKeys: nil)
                .filter { $0.pathExtension == "swift" }.min { $0.lastPathComponent < $1.lastPathComponent })
        let original = try String(contentsOf: file, encoding: .utf8)
        let base = original.split(separator: "\n", omittingEmptySubsequences: false).count - (original.hasSuffix("\n") ? 1 : 0)
        let plantedLines = Self.planted.split(separator: "\n", omittingEmptySubsequences: false)
        let tryLine = try #require(plantedLines.firstIndex { $0.contains("plantedTypecheckThrows()") && !$0.contains("func") })
        let switchLine = try #require(plantedLines.firstIndex { $0.contains("switch light") })
        try (original + Self.planted).write(to: file, atomically: true, encoding: .utf8)
        let path = file.path(percentEncoded: false)

        // Act
        let result = try await Tooling.run(
            URL(filePath: "/bin/bash"),
            arguments: [
                Tooling.script("typecheck-tests.sh").path(percentEncoded: false), "--no-build", "--scratch-path", scratchPath, "--slots", "4",
                "--sources", "FabricCoreTests=\(broken.path(percentEncoded: false))",
                "--sources", "FabricJSONTests=\(clean.path(percentEncoded: false))",
            ])

        // Assert
        let output = result.standardOutput + result.standardError
        let errors = output.split(separator: "\n").filter { $0.contains(": error: ") }
        #expect(result.status == 1, "\(output)")
        #expect(!output.contains("\u{1B}["), "colour codes in the output: \(output)")
        #expect(errors.contains { $0.hasPrefix("\(path):\(base + tryLine + 1):") && $0.contains("call can throw but is not marked with 'try'") }, "\(output)")
        #expect(errors.contains { $0.hasPrefix("\(path):\(base + switchLine + 1):") && $0.contains("switch must be exhaustive") }, "\(output)")
        #expect(errors.count == 2, "\(output)")
        let lines = output.split(separator: "\n")
        #expect(lines.contains { $0.hasPrefix("typecheck-tests: FabricCoreTests: ") && $0.hasSuffix(", failed") }, "\(output)")
        #expect(lines.contains { $0.hasPrefix("typecheck-tests: FabricJSONTests: ") && $0.hasSuffix(", ok") }, "\(output)")
    }

    /// The SwiftPM build folder of this bundle: the folder holding the `out` folder the bundle lies in.
    static func buildFolder() throws -> String {
        var folder = Bundle(for: Anchor.self).bundleURL
        while folder.lastPathComponent != "out", folder.pathComponents.count > 1 {
            folder = folder.deletingLastPathComponent()
        }
        let scratch = folder.deletingLastPathComponent()
        let descriptions = folder.appending(path: "Intermediates.noindex/XCBuildData", directoryHint: .isDirectory)
        try #require(FileManager.default.fileExists(atPath: descriptions.path(percentEncoded: false)), "no build folder above \(Bundle(for: Anchor.self).bundleURL.path())")
        return scratch.path(percentEncoded: false)
    }

    /// A copy of a test target's folder in the test's scratch scope.
    static func copy(target: String) throws -> URL {
        let copy = try Tooling.makeScratchDirectory().appending(path: target, directoryHint: .isDirectory)
        try FileManager.default.copyItem(at: Tooling.repositoryRoot.appending(path: "Tests/\(target)", directoryHint: .isDirectory), to: copy)
        return copy
    }
}
