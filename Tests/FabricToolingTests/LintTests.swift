import FabricTestScratchTesting
import Foundation
import Testing

/// Exercise the positive and negative security fixtures without pinning diagnostic text,
/// file order, worker counts or how tools are launched.
@Suite(.scratchDirectory)
struct LintTests {
    @Test(arguments: ["L4", "L5", "L12", "L14", "L25", "L27", "L30", "L32", "L33", "L36", "L40", "L41", "L44", "L45", "L47", "L48"])
    func detectsViolations(_ rule: String) async throws {
        let root = Tooling.lintFixtures.appending(path: rule)
        let cases = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        for folder in cases where !folder.lastPathComponent.hasPrefix(".") {
            let result = try await Tooling.run(
                Tooling.script("lint.sh"), arguments: ["--root", folder.path(percentEncoded: false), "--rules", rule])
            let bad = folder.lastPathComponent.hasPrefix("bad")
            #expect(result.status == (bad ? 1 : 0), "\(folder.lastPathComponent): \(result.standardError) \(result.standardOutput)")
            #expect(result.standardOutput.contains("\(rule) ") == bad, "\(folder.lastPathComponent)")
        }
    }
}
