import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// AA-T20 (agent access 4.9, 5.1): free text leaves agent access through one encoder, and Fabric's sentences take only
/// the user's own identifiers, both checked by the real compiler against this test build's modules. Compile fixtures
/// written at run time put a `String` in an output field and a checked identifier that is not the user's own, a
/// labelled identifier, a room ID or an alias into an error template, a step template (19.3's conversation among them),
/// a channel line and a resource title; each must fail to build for its own reason, while a control file making the
/// same calls with the types the templates take (the user's own identifier, `UntrustedText`, a labelled identifier in
/// a field) builds clean. The reveal allowlist holds one agent-access file, `TextValues.swift`.
///
/// A suite of its own because its one test spawns `swiftc`, which loads the modules: scripts/test-classes.txt gives it
/// the `process` class (TESTING.md rule 6), as `RelayWrapperCompilerTests`, while the rest of FabricAgentAccessTests
/// stays `unit`.
@Suite(.scratchDirectory) struct FreeTextEncoderCompilerTests {
    /// The checkout this test file belongs to.
    private static let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    /// The imports every fixture file starts with.
    private static let imports = """
        import FabricAgentAccess
        import FabricCore
        import FabricMCP
        import FabricRuntime

        """

    /// Calls that must build: the same API with the types the templates and fields take.
    private static let control = imports + """
        struct DataOutput: ToolOutput { let name: UntrustedText; static let shape = ObjectShape(DataOutput.init(name:), Field("name", \\.name, doc: "A name.")) }
        struct IdentifierOutput: ToolOutput { let id: LabelledIdentifier; static let shape = ObjectShape(IdentifierOutput.init(id:), Field("id", \\.id, doc: "An ID.")) }
        func ownInFailure(_ id: OwnIdentifier) -> FailureValues { FailureValues(account: id, number: 1) }
        func slotsInTemplate() -> FailureTemplate { "\\(.account) refused \\(.number) times (\\(.fact))." }
        func ownInStep() throws -> StepTemplate { try StepTemplate("{client} wants to change a setting for {account}.") }
        func roomInStepRow(_ id: RoomId) -> StepRow { StepRow(label: .conversation, value: .room(id)) }
        func ownInChannel(_ id: OwnIdentifier) -> ChannelLine { "Fabric: an invitation for \\(id)." }
        func ownInTitle(_ resource: AnyAccessResource, _ id: OwnIdentifier) -> String { resource.title(of: id) }

        """

    /// One refused construct per line, each with the text its error must contain.
    private static let refused: [(code: String, reason: String)] = [
        (#"struct LeakingOutput: ToolOutput { let name: String; static let shape = ObjectShape(LeakingOutput.init(name:), Field("name", \.name, doc: "A name.")) }"#, "SchemaValue"),
        ("func checkedInFailure(_ id: CheckedIdentifier) -> FailureValues { FailureValues(account: id) }", "'OwnIdentifier'"),
        ("func labelledInFailure(_ id: LabelledIdentifier) -> FailureValues { FailureValues(account: id) }", "'OwnIdentifier'"),
        ("func roomInFailure(_ id: RoomId) -> FailureValues { FailureValues(account: id) }", "'OwnIdentifier'"),
        ("func aliasInFailure(_ id: RoomAlias) -> FailureValues { FailureValues(account: id) }", "'OwnIdentifier'"),
        ("func strangerInFailure(_ id: UserId) -> FailureValues { FailureValues(account: AccountRef(id)) }", "'OwnIdentifier'"),
        (#"func checkedInTemplate(_ id: CheckedIdentifier) -> FailureTemplate { "\(id) refused." }"#, "'FailureSlot'"),
        (#"func roomInTemplate(_ id: RoomId) -> FailureTemplate { "\(id) refused." }"#, "'FailureSlot'"),
        (#"func checkedInStep(_ id: CheckedIdentifier) throws -> StepTemplate { try StepTemplate("\(id) wants this.") }"#, "StaticString"),
        (#"func roomInStep(_ id: RoomId) throws -> StepTemplate { try StepTemplate("Rename \(id).") }"#, "StaticString"),
        ("func roomInStepSlot(_ id: RoomId) -> StepSlot { .room(id) }", "'room'"),
        (#"func checkedInChannel(_ id: CheckedIdentifier) -> ChannelLine { "Fabric: a message from \(id)." }"#, "'OwnIdentifier'"),
        (#"func labelledInChannel(_ id: LabelledIdentifier) -> ChannelLine { "Fabric: a message from \(id)." }"#, "'OwnIdentifier'"),
        (#"func roomInChannel(_ id: RoomId) -> ChannelLine { "Fabric: a message in \(id)." }"#, "'OwnIdentifier'"),
        (#"func aliasInChannel(_ id: RoomAlias) -> ChannelLine { "Fabric: a message in \(id)." }"#, "'OwnIdentifier'"),
        (#"func textInChannel(_ text: String) -> ChannelLine { "Fabric: \(text)" }"#, "'OwnIdentifier'"),
        ("func checkedInTitle(_ resource: AnyAccessResource, _ id: CheckedIdentifier) -> String { resource.title(of: id) }", "'OwnIdentifier"),
        ("func labelledInTitle(_ resource: AnyAccessResource, _ id: LabelledIdentifier) -> String { resource.title(of: id) }", "'OwnIdentifier"),
        ("func roomInTitle(_ resource: AnyAccessResource, _ id: RoomId) -> String { resource.title(of: id) }", "'OwnIdentifier"),
        ("func aliasInTitle(_ resource: AnyAccessResource, _ id: RoomAlias) -> String { resource.title(of: id) }", "'OwnIdentifier"),
    ]

    /// Every refused construct fails to build on its own line for its own reason and nothing else fails; the control
    /// builds clean; `TextValues.swift` is the only agent-access entry of the reveal allowlist.
    @Test func freeTextHasOneEncoder() async throws {
        // Arrange
        let scratch = try TestScratch.newFolder(named: "free-text")
        try Self.control.write(to: scratch.appending(path: "control.swift"), atomically: true, encoding: .utf8)
        let firstLine = Self.imports.split(separator: "\n", omittingEmptySubsequences: false).count
        try (Self.imports + Self.refused.map(\.code).joined(separator: "\n") + "\n").write(
            to: scratch.appending(path: "refused.swift"), atomically: true, encoding: .utf8)
        let allowlist = try String(contentsOf: Self.root.appending(path: "scripts/reveal-allowlist.txt"), encoding: .utf8)

        // Act
        let diagnostics = try await Self.typecheck(["control.swift", "refused.swift"], in: scratch)
        let errors = Self.errors(in: diagnostics)
        let agentAccessEntries = allowlist.split(separator: "\n").map(String.init).filter { $0.hasPrefix("Sources/FabricAgentAccess/") }

        // Assert
        #expect(errors.filter { $0.file != "refused.swift" }.isEmpty, "\(diagnostics)")
        #expect(Set(errors.map(\.line)) == Set(Self.refused.indices.map { $0 + firstLine }), "\(diagnostics)")
        for (index, construct) in Self.refused.enumerated() {
            let messages = errors.filter { $0.file == "refused.swift" && $0.line == index + firstLine }.map(\.message)
            #expect(messages.contains { $0.contains(construct.reason) }, "\(construct.code): \(messages)")
        }
        #expect(agentAccessEntries == ["Sources/FabricAgentAccess/Wire/TextValues.swift"])
    }

    /// One compiler error: the file, the line and the message.
    private struct CompilerError: Sendable {
        /// The file name.
        let file: String
        /// The line.
        let line: Int
        /// The message.
        let message: String
    }

    /// The errors of `diagnostics`, the compiler's `<file>:<line>:<column>: error: <message>` lines.
    private static func errors(in diagnostics: String) -> [CompilerError] {
        diagnostics.split(separator: "\n").compactMap { line in
            let parts = line.split(separator: ":", maxSplits: 4, omittingEmptySubsequences: false)
            guard parts.count == 5, parts[3] == " error", let number = Int(parts[1]) else {
                return nil
            }
            return CompilerError(file: String(parts[0]), line: number, message: String(parts[4]))
        }
    }

    /// `-I` for each C module of the package that checks in its module map beside its header (FabricCore imports
    /// FabricCrashFile), as `scripts/check-unloggable.sh` passes them: a debug module loads the C modules it imports, so
    /// a compiler that cannot find one fails every file with "missing required module", which this test then reports.
    private static func cModuleSearchPaths() throws -> [String] {
        let sources = root.appending(path: "Sources", directoryHint: .isDirectory)
        return try FileManager.default.contentsOfDirectory(atPath: sources.path(percentEncoded: false)).sorted().flatMap { target in
            let include = sources.appending(path: "\(target)/include", directoryHint: .isDirectory)
            let map = include.appending(path: "module.modulemap").path(percentEncoded: false)
            return FileManager.default.fileExists(atPath: map) ? ["-I", include.path(percentEncoded: false)] : []
        }
    }

    /// Type-checks `files` in `folder` against this test build's modules with the package's flags and returns the
    /// compiler's diagnostics; the compiler runs in `folder` on relative names, so every diagnostic starts with one.
    private static func typecheck(_ files: [String], in folder: URL) async throws -> String {
        let arguments = ProcessInfo.processInfo.arguments
        let testBinary = arguments.firstIndex(of: "--test-bundle-path").map { URL(filePath: arguments[$0 + 1]) }
        let bundle = testBinary.flatMap { binary in
            sequence(first: binary) { $0.deletingLastPathComponent() }.prefix(6).first { $0.pathExtension == "xctest" }
        }
        let modules = bundle?.deletingLastPathComponent() ?? root.appending(path: ".build/debug", directoryHint: .isDirectory)
        let report = folder.appending(path: "diagnostics.txt")
        try Data().write(to: report)
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/env")
        process.arguments =
            [
                "swiftc", "-typecheck", "-swift-version", "6", "-package-name", swiftPMPackageName(ofCheckoutAt: root), "-I",
                modules.resolvingSymlinksInPath().path(percentEncoded: false), "-diagnostic-style", "llvm", "-enable-upcoming-feature", "ExistentialAny",
                "-enable-upcoming-feature", "InternalImportsByDefault", "-enable-upcoming-feature", "MemberImportVisibility",
                "-continue-building-after-errors",
            ] + (try cModuleSearchPaths()) + files
        process.currentDirectoryURL = folder
        let childTemporary = try TestScratch.newFolder(named: "free-text-tmp")
        process.environment = ProcessInfo.processInfo.environment.merging(["TMPDIR": childTemporary.path(percentEncoded: false)]) { _, new in new }
        let handle = try FileHandle(forWritingTo: report)
        process.standardError = handle
        process.standardOutput = handle
        try await runToEnd(process)
        try handle.close()
        return try String(contentsOf: report, encoding: .utf8)
    }

    /// The `-package-name` SwiftPM gives the modules of the package checked out at `root`: the lower-cased folder name
    /// made a C99 extended identifier, every character that cannot appear in one becoming `_` and a leading digit too.
    private static func swiftPMPackageName(ofCheckoutAt root: URL) -> String {
        let identity = root.lastPathComponent.lowercased().precomposedStringWithCanonicalMapping.unicodeScalars
        let mangled = String(
            String.UnicodeScalarView(
                identity.map { scalar in
                    switch scalar {
                    case "a"..."z", "A"..."Z", "0"..."9", "_": scalar
                    case _ where !scalar.isASCII && scalar.properties.isAlphabetic: scalar
                    default: "_"
                    }
                }))
        guard let first = mangled.first, first.isWholeNumber else {
            return mangled
        }
        return "_" + mangled.dropFirst()
    }

    /// Runs `process` to its end without holding a thread of the cooperative pool: its termination handler resumes
    /// the test.
    private static func runToEnd(_ process: Process) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            process.terminationHandler = { _ in continuation.resume() }
            do {
                try process.run()
            } catch {
                process.terminationHandler = nil
                continuation.resume(throwing: error)
            }
        }
    }
}
