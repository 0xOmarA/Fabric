import Foundation
import Testing

/// The owner's app is a release build and holds no fault-injection reader: the crash points' process-wide arming, its
/// environment reader and the name `FABRIC_CRASH_POINTS` are compiled only into debug builds (`CrashPoint.swift`), so a
/// release binary contains neither the string nor a function that reads it, which the owner's build check confirms on
/// the binary (`scripts/preview/check.py`). This keeps every such line of the shipped modules' sources inside an
/// `#if DEBUG` branch; the test-support modules, which never ship, may arm freely.
struct CrashPointsDebugOnlyTests {
    /// The source modules that never ship in the app (backbone G4) and may use the arming outside `#if DEBUG`.
    static let testSupport: Set<String> = [
        "FabricTestHarness", "FabricTestDoubles", "FabricTestScratch", "FabricTestScratchTesting", "FabricTestBeeps", "FabricTestTime",
        "FabricTestStore", "FabricTestServer", "FabricMCPTesting", "FabricHostKit", "FabricAgentAccessFixtures", "FabricHost", "FabricBench",
    ]

    /// What must exist in debug builds only, wherever a shipped module names it: the variable's name, and every use of
    /// the arming.
    static let uses = ["\"FABRIC_CRASH_POINTS\"", "CrashPoints.environmentVariable", "CrashPoints.arm", "CrashPoints.disarm", "CrashPoints.decision"]
    /// What must exist in debug builds only in `CrashPoint.swift`: the declarations of the arming and its reader.
    static let declarations = [
        "static let environmentVariable", "static let arming", "static func arm(", "static func disarm(", "static func decision(",
        "static func environmentArming(", "func debugReach(",
    ]

    /// The 1-based numbers of the lines of `text` that lie in the true branch of an `#if DEBUG` (or the `#else` of an
    /// `#if !DEBUG`), nested conditions included.
    static func debugLines(of text: String) -> Set<Int> {
        enum Branch { case debug, release, other }
        var stack: [Branch] = []
        var lines: Set<Int> = []
        for (offset, line) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("#if ") {
                let condition = trimmed.dropFirst(4).trimmingCharacters(in: .whitespaces)
                stack.append(condition == "DEBUG" ? .debug : condition == "!DEBUG" ? .release : .other)
            } else if trimmed.hasPrefix("#else"), let last = stack.popLast() {
                stack.append(last == .debug ? .release : last == .release ? .debug : .other)
            } else if trimmed.hasPrefix("#endif") {
                _ = stack.popLast()
            } else if stack.contains(.debug) {
                lines.insert(offset + 1)
            }
        }
        return lines
    }

    /// Every line of a shipped module's source that names the variable or declares or calls the arming is in a debug
    /// branch; `CrashPoint.swift` itself has such lines, so the check is not vacuous.
    @Test func crashPointArmingIsCompiledIntoDebugBuildsOnly() throws {
        // Arrange
        let sources = Tooling.repositoryRoot.appending(path: "Sources", directoryHint: .isDirectory)
        let modules = try FileManager.default.contentsOfDirectory(atPath: sources.path(percentEncoded: false)).filter { !Self.testSupport.contains($0) }
        var found: [String] = []
        var outside: [String] = []

        // Act
        for module in modules {
            let folder = sources.appending(path: module, directoryHint: .isDirectory)
            let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)?
                .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" } ?? []
            for file in files {
                let text = try String(contentsOf: file, encoding: .utf8)
                let isCrashPoint = module == "FabricCore" && file.lastPathComponent == "CrashPoint.swift"
                let patterns = isCrashPoint ? Self.uses + Self.declarations : Self.uses
                guard isCrashPoint || text.contains("CrashPoints") || text.contains("FABRIC_CRASH_POINTS") else {
                    continue
                }
                let debug = Self.debugLines(of: text)
                for (offset, line) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
                    let code = line.trimmingCharacters(in: .whitespaces)
                    guard !code.hasPrefix("//"), patterns.contains(where: { code.contains($0) }) else {
                        continue
                    }
                    let place = "\(module)/\(file.lastPathComponent):\(offset + 1)"
                    found.append(place)
                    if !debug.contains(offset + 1) {
                        outside.append(place)
                    }
                }
            }
        }

        // Assert
        #expect(found.contains { $0.hasPrefix("FabricCore/CrashPoint.swift:") })
        #expect(outside.sorted() == [], "outside #if DEBUG in a shipped module: \(outside.sorted())")
    }
}
