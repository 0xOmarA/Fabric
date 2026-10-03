import Foundation
import Testing

/// Lint L3 over `Sources/FabricE2EE/CryptoState/` (EI E3, backbone 5.5): crypto-state lookups answer with
/// domain enums such as `found` and `confirmedAbsent`, never with an `Optional`.
struct CryptoStateLintTests {
    /// The real `CryptoState/` folder has no L3 finding, and the same folder with one added `package func`
    /// returning an `Optional` has exactly that finding, so the rule really scans these files.
    @Test func repositoriesNeverReturnOptional() throws {
        // Arrange
        let scratch = try LintScratch.cryptoStateCopy(injecting: "package func lookup(_ id: Int) -> Int? { nil }")
        defer { try? FileManager.default.removeItem(at: scratch) }

        // Act
        let real = try LintScratch.runL3(root: LintScratch.repositoryRoot)
        let injected = try LintScratch.runL3(root: scratch)

        // Assert
        #expect(real.findings.filter { $0.contains("Sources/FabricE2EE/CryptoState/") }.isEmpty, "\(real.findings)")
        #expect(injected.status == 1)
        #expect(injected.findings.count == 1)
        #expect(injected.findings.first?.hasPrefix("L3 Sources/FabricE2EE/CryptoState/Injected.swift:3:") == true)
        #expect(try LintScratch.swiftFileCount(in: scratch) > 10)
    }
}

/// The lint script run over the repository or a scratch copy of the crypto-state sources.
enum LintScratch {
    /// The repository root, derived from this file's location.
    static let repositoryRoot = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent()

    /// A scratch root holding a copy of `Sources/FabricE2EE/CryptoState/` plus `Injected.swift` with `line`.
    static func cryptoStateCopy(injecting line: String) throws -> URL {
        let root = FileManager.default.temporaryDirectory.appending(path: "fabric-l3-\(UUID().uuidString)")
        let target = root.appending(path: "Sources/FabricE2EE/CryptoState", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(
            at: repositoryRoot.appending(path: "Sources/FabricE2EE/CryptoState", directoryHint: .isDirectory), to: target)
        try "/// Injected.\nenum Injected {\n    \(line)\n}\n".write(
            to: target.appending(path: "Injected.swift"), atomically: true, encoding: .utf8)
        return root
    }

    /// The number of Swift files below `root`.
    static func swiftFileCount(in root: URL) throws -> Int {
        let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)
        return (enumerator?.allObjects ?? []).compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }.count
    }

    /// Runs `scripts/lint.sh --root root --rules L3`.
    static func runL3(root: URL) throws -> LintRun {
        let output = FileManager.default.temporaryDirectory.appending(path: "fabric-l3-out-\(UUID().uuidString)")
        guard FileManager.default.createFile(atPath: output.path(percentEncoded: false), contents: nil) else {
            throw LintRunError.noOutputFile
        }
        defer { try? FileManager.default.removeItem(at: output) }
        let process = Process()
        process.executableURL = URL(filePath: "/bin/bash")
        process.arguments = [
            repositoryRoot.appending(path: "scripts/lint.sh").path(percentEncoded: false), "--root",
            root.path(percentEncoded: false), "--rules", "L3",
        ]
        let handle = try FileHandle(forWritingTo: output)
        process.standardOutput = handle
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        try handle.close()
        let text = try String(contentsOf: output, encoding: .utf8)
        return LintRun(
            status: process.terminationStatus, findings: text.split(separator: "\n").map(String.init).filter { $0.hasPrefix("L3 ") })
    }
}

/// One lint run.
struct LintRun {
    /// The exit status.
    let status: Int32
    /// The `L3` finding lines.
    let findings: [String]
}

/// Why a lint run could not start.
enum LintRunError: Error {
    /// The output file could not be created.
    case noOutputFile
}
