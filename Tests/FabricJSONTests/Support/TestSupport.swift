import FabricJSON
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// The parent of every FabricJSON suite. Serialized, so the large corpora of one suite never overlap another.
@Suite(.serialized, .scratchDirectory) struct FabricJSONSuite {}

/// What a finished child process produced.
struct ProcessOutput: Sendable {
    /// Exit status.
    let status: Int32
    /// Everything written to standard output.
    let standardOutput: Data
    /// Everything written to standard error, as text.
    let standardError: String
}

/// Failures of the test helpers.
enum SupportError: Error {
    /// The Python counterpart of `.tools/venv` is missing.
    case pythonMissing(String)
    /// A scratch file could not be created.
    case scratchUnavailable(String)
}

/// Files, processes and the Python counterpart shared by the FabricJSON tests.
enum Support {
    /// The repository root, derived from this file's location.
    static let repositoryRoot = URL(filePath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    /// The Python interpreter of the third-party counterparts (`FABRIC_PYTHON`, else `.tools/venv`).
    static func python() throws -> URL {
        let path = ProcessInfo.processInfo.environment["FABRIC_PYTHON"]
            ?? repositoryRoot.appending(path: ".tools/venv/bin/python").path(percentEncoded: false)
        guard FileManager.default.isExecutableFile(atPath: path) else {
            throw SupportError.pythonMissing(path)
        }
        return URL(filePath: path)
    }

    /// Runs `script` with the counterpart Python and the given arguments.
    static func runPython(_ script: String, arguments: [String]) throws -> ProcessOutput {
        let scratch = try TestScratch.newFolder(named: "json")
        let scriptURL = scratch.appending(path: "oracle.py")
        try script.write(to: scriptURL, atomically: true, encoding: .utf8)
        return try run(try python(), arguments: [scriptURL.path(percentEncoded: false)] + arguments)
    }

    /// Runs an executable to completion; output goes through files so a chatty child never blocks.
    static func run(_ executable: URL, arguments: [String]) throws -> ProcessOutput {
        let scratch = try TestScratch.newFolder(named: "json")
        let outputURL = scratch.appending(path: "stdout")
        let errorURL = scratch.appending(path: "stderr")
        guard FileManager.default.createFile(atPath: outputURL.path(percentEncoded: false), contents: nil),
            FileManager.default.createFile(atPath: errorURL.path(percentEncoded: false), contents: nil)
        else {
            throw SupportError.scratchUnavailable(scratch.path(percentEncoded: false))
        }
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        let output = try FileHandle(forWritingTo: outputURL)
        let error = try FileHandle(forWritingTo: errorURL)
        process.standardOutput = output
        process.standardError = error
        process.standardInput = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        try output.close()
        try error.close()
        return ProcessOutput(
            status: process.terminationStatus, standardOutput: try Data(contentsOf: outputURL),
            standardError: try String(contentsOf: errorURL, encoding: .utf8))
    }

    /// Writes one base64 line per document.
    static func writeBase64Lines(_ documents: [[UInt8]], to url: URL) throws {
        let text = documents.map { Data($0).base64EncodedString() }.joined(separator: "\n") + "\n"
        try text.write(to: url, atomically: true, encoding: .utf8)
    }
}

/// A deterministic generator (SplitMix64), so every corpus is the same on every run.
struct SeededGenerator: RandomNumberGenerator {
    /// The state.
    private var state: UInt64

    /// A generator from a seed.
    init(seed: UInt64) {
        state = seed
    }

    /// The generator of item `index` of a corpus seeded with `seed`. Its seed is the `index`-th output of SplitMix64
    /// from `seed`, so an item's inputs depend only on the corpus seed and its index: a shard of a corpus generates
    /// exactly its own items, in any order, and the same items every run.
    init(seed: UInt64, item index: Int) {
        var base = SeededGenerator(seed: seed &+ UInt64(truncatingIfNeeded: index) &* 0x9E37_79B9_7F4A_7C15)
        state = base.next()
    }

    /// The next 64 random bits.
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var mixed = state
        mixed = (mixed ^ (mixed >> 30)) &* 0xBF58_476D_1CE4_E5B9
        mixed = (mixed ^ (mixed >> 27)) &* 0x94D0_49BB_1331_11EB
        return mixed ^ (mixed >> 31)
    }
}

/// An in-memory `JSONByteSource`, optionally failing from an offset, to drive the reader's source path.
struct MemorySource: JSONByteSource {
    /// The body.
    let bytes: [UInt8]
    /// Where reads start failing.
    let failure: SourceFailure

    /// A source over `bytes` that fails as `failure` says.
    init(bytes: [UInt8], failure: SourceFailure = .never) {
        self.bytes = bytes
        self.failure = failure
    }

    /// The body length.
    var byteCount: Int { bytes.count }

    /// The bytes of `range`, unless the range reaches the failing offset.
    func read(_ range: Range<Int>) throws(JSONByteSourceError) -> [UInt8] {
        switch failure {
        case .from(let offset) where range.upperBound > offset:
            throw .unreadable(offset: max(offset, range.lowerBound))
        case .never, .from:
            return Array(bytes[range])
        }
    }
}

/// When a `MemorySource` fails.
enum SourceFailure {
    /// Never.
    case never
    /// For every read reaching this offset.
    case from(offset: Int)
}
