import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Synchronization
import Testing

/// Who can create a sealing key (EI 1.6, C6, attack R1-B8; the lint L5 allowlist rule for the creator).
@Suite(.scratchDirectory)
struct SealingKeyCreatorConstructionTests {
    /// `SealingKeyCreator` is constructed only in its own file and in the app's login flow (`Login/`): its
    /// initialiser is internal to FabricAccount, so no other target compiles a construction, and the source scan
    /// finds no construction anywhere else and no mention at all in the agent role's sources. The scanner itself
    /// is shown to catch a construction planted in an agent-role file.
    @Test func agentCannotConstructSealingKeyCreator() throws {
        // Arrange
        let root = RepositorySources.root
        let planted = try TestScratch.newFolder(named: "account")
        let plantedFile = planted.appending(path: "Sources/FabricAgentRole/Planted.swift")
        try FileManager.default.createDirectory(at: plantedFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "let creator = SealingKeyCreator(custodian: custodian)\n".write(to: plantedFile, atomically: true, encoding: .utf8)

        // Act
        let naming = try RepositorySources.namingFiles(under: root)
        let constructions = try RepositorySources.constructions(in: naming)
        let agentMentions = try RepositorySources.mentions(in: naming, folder: "Sources/FabricAgentRole")
        let initialiser = try RepositorySources.initialiserDeclaration(under: root)
        let plantedConstructions = try RepositorySources.constructions(in: RepositorySources.namingFiles(under: planted))

        // Assert
        let allowed = constructions.filter { RepositorySources.isAllowed($0) }
        #expect(constructions == allowed, "constructions outside the allowlist: \(constructions)")
        #expect(constructions.contains("Sources/FabricAccount/Keychain/SealingKeyCreator.swift") == false)
        #expect(agentMentions.isEmpty)
        #expect(initialiser == "init(custodian: KeyCustodian) {")
        #expect(plantedConstructions == ["Sources/FabricAgentRole/Planted.swift"])
    }
}

/// A scan of the repository's Swift sources for constructions of `SealingKeyCreator`.
enum RepositorySources {
    /// The repository root, derived from this file's location.
    static let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent()

    /// The files allowed to construct a creator: the app's login flow.
    static func isAllowed(_ path: String) -> Bool {
        path.hasPrefix("Sources/FabricAccount/Login/")
    }

    /// The repository-relative paths of the files among `naming` (see `namingFiles`) whose code (comments and string
    /// literals removed) constructs a `SealingKeyCreator`, apart from the type's own declaration.
    static func constructions(in naming: [SourceFile]) throws -> [String] {
        let pattern = try Regex(#"(^|[^A-Za-z0-9_])SealingKeyCreator\s*(\.\s*init)?\s*\("#)
        return try naming.filter { file in
            constructs(try code(of: file.url), pattern)
        }.map(\.path)
    }

    /// Whether `code` matches `pattern` at one of its mentions of the type: the pattern is tried on the text from the
    /// character before each mention to 200 characters after it, which holds any construction, instead of at every
    /// position of the file, where the regex engine spends most of the scan.
    private static func constructs(_ code: String, _ pattern: Regex<AnyRegexOutput>) -> Bool {
        var rest = code.startIndex..<code.endIndex
        while let mention = code.range(of: "SealingKeyCreator", range: rest) {
            let from = mention.lowerBound == code.startIndex ? mention.lowerBound : code.index(before: mention.lowerBound)
            let to = code.index(mention.upperBound, offsetBy: 200, limitedBy: code.endIndex) ?? code.endIndex
            if code[from..<to].contains(pattern) {
                return true
            }
            rest = mention.upperBound..<code.endIndex
        }
        return false
    }

    /// The paths of the files among `naming` under `folder` whose code names `SealingKeyCreator` at all.
    static func mentions(in naming: [SourceFile], folder: String) throws -> [String] {
        try naming.filter { $0.path.hasPrefix(folder + "/") }.filter { file in
            try code(of: file.url).contains("SealingKeyCreator")
        }.map(\.path)
    }

    /// The creator's initialiser line, trimmed: it carries no `package` or `public` modifier.
    static func initialiserDeclaration(under root: URL) throws -> String {
        let file = root.appending(path: "Sources/FabricAccount/Keychain/SealingKeyCreator.swift")
        let line = try code(of: file).split(separator: "\n").first { $0.contains("init(custodian:") } ?? ""
        return line.trimmingCharacters(in: .whitespaces)
    }

    /// The Swift files under `root/Sources` whose text names `SealingKeyCreator` anywhere (code, comment or string):
    /// every file whose code could construct or mention one. Only these pay for stripping comments and literals, which
    /// a regex over every line of every source file would spend seconds on; the search over the rest is Foundation's
    /// compiled string search, since a search compiled into this debug test bundle takes most of a second.
    ///
    /// The files are read eight at a time on Dispatch's threads, since reading the tree one file after another is what
    /// the scan's time goes to; the result keeps the tree's sorted order.
    static func namingFiles(under root: URL) throws -> [SourceFile] {
        let files = try swiftFiles(under: root)
        let names = Mutex([Bool?](repeating: nil, count: files.count))
        DispatchQueue.concurrentPerform(iterations: 8) { lane in
            for index in stride(from: lane, to: files.count, by: 8) {
                let text = try? NSString(contentsOf: files[index].url, encoding: String.Encoding.utf8.rawValue)
                let named = text.map { $0.contains("SealingKeyCreator") }
                names.withLock { $0[index] = named }
            }
        }
        let found = names.withLock { $0 }
        return try zip(files, found).filter { file, named in
            guard let named else {
                throw SourceScanFailure.unreadable(file.path)
            }
            return named
        }.map(\.0)
    }

    /// Every Swift file under `root/Sources`, with its repository-relative path.
    private static func swiftFiles(under root: URL) throws -> [SourceFile] {
        let sources = root.appending(path: "Sources", directoryHint: .isDirectory)
        guard let walker = FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil) else {
            return []
        }
        let prefix = root.standardizedFileURL.path(percentEncoded: false)
        return walker.compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }.map { url in
            let full = url.standardizedFileURL.path(percentEncoded: false)
            return SourceFile(url: url, path: String(full.dropFirst(prefix.count)).trimmingPrefix("/").description)
        }.sorted { $0.path < $1.path }
    }

    /// A file's text with `//` comments and the contents of string literals removed, so documentation that
    /// names the type is not a construction.
    /// Only lines holding a quote run the literal regex, which is what the scan spends its time on; a line without one
    /// has no literal to remove.
    private static func code(of file: URL) throws -> String {
        let literal = try Regex(#""([^"\\]|\\.)*""#)
        return try String(contentsOf: file, encoding: .utf8).split(separator: "\n", omittingEmptySubsequences: false)
            .map { line in
                let withoutStrings = line.contains("\"") ? line.replacing(literal, with: "\"\"") : line
                return withoutStrings.firstRange(of: "//").map { String(withoutStrings[..<$0.lowerBound]) } ?? String(withoutStrings)
            }
            .joined(separator: "\n")
    }
}

/// Why the scan could not cover the sources.
enum SourceScanFailure: Error {
    /// A Swift file could not be read as UTF-8.
    case unreadable(String)
}

/// One scanned file.
struct SourceFile {
    /// Its location.
    let url: URL
    /// Its repository-relative path.
    let path: String
}
