import FabricAPI
import FabricCore
import FabricJSON
@testable import FabricNet
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// Where `ResponseCollector` keeps a body while it arrives (backbone 2.1; BB-A22): a body whose head declares a
/// length above the spill threshold goes to its spill file from the first byte, a body of declared length is held in
/// one buffer reserved at that length, and any other body is held as its delivered chunks and written to the spill
/// file chunk by chunk when it passes the threshold.
@Suite(.scratchDirectory)
struct ResponseCollectorTests {
    /// A body whose `Content-Length` is above the threshold has its first chunk, and only it, in the partial spill
    /// file before the second arrives, and finishes as the complete spill file holding every byte.
    @Test func bodyDeclaredAboveThresholdIsInSpillFileFromFirstChunk() throws {
        // Arrange
        let plan = try Self.plan(threshold: 1_024)
        let observer = RecordingObserver()
        let collector = ResponseCollector(observer: observer, destination: .spill(plan))
        let chunks = Self.chunks(count: 8, size: 512)

        // Act
        collector.received(head: try CollectorWorkload.response(fields: ["Content-Length": "4096"]))
        collector.received(data: chunks[0])
        let afterFirst = try? Data(contentsOf: plan.partial)
        chunks.dropFirst().forEach { collector.received(data: $0) }
        collector.finished(error: nil)

        // Assert
        #expect(afterFirst == chunks[0])
        #expect(try Self.spilledBytes(of: observer) == Array(chunks.joined()))
        #expect(try Data(contentsOf: plan.complete) == Data(chunks.joined()))
    }

    /// A gzip body whose encoded `Content-Length` is above the threshold also spills from its first chunk, since
    /// the decoded body URLSession delivers is at least about that large.
    @Test func encodedBodyDeclaredAboveThresholdIsInSpillFileFromFirstChunk() throws {
        // Arrange
        let plan = try Self.plan(threshold: 1_024)
        let observer = RecordingObserver()
        let collector = ResponseCollector(observer: observer, destination: .spill(plan))
        let chunk = Self.chunks(count: 1, size: 100)[0]

        // Act
        collector.received(head: try CollectorWorkload.response(fields: ["Content-Length": "2000", "Content-Encoding": "gzip"]))
        collector.received(data: chunk)
        let afterFirst = try? Data(contentsOf: plan.partial)

        // Assert
        #expect(afterFirst == chunk)
    }

    /// A body without `Content-Length` stays out of the spill file up to the threshold, then the file holds every
    /// chunk in delivery order, and the body finishes as that file.
    @Test func undeclaredBodyPassingThresholdSpillsEveryChunkInOrder() throws {
        // Arrange
        let plan = try Self.plan(threshold: 1_024)
        let observer = RecordingObserver()
        let collector = ResponseCollector(observer: observer, destination: .spill(plan))
        let chunks = Self.chunks(count: 10, size: 300)

        // Act
        collector.received(head: try CollectorWorkload.response(fields: [:]))
        chunks.prefix(3).forEach { collector.received(data: $0) }
        let belowThreshold = FileManager.default.fileExists(atPath: plan.partial.path(percentEncoded: false))
        chunks.dropFirst(3).forEach { collector.received(data: $0) }
        collector.finished(error: nil)

        // Assert
        #expect(belowThreshold == false)
        #expect(try Self.spilledBytes(of: observer) == Array(chunks.joined()))
    }

    /// A body below the threshold finishes in memory with every byte in order, with and without a declared length.
    @Test(arguments: [["Content-Length": "3000"], [:]])
    func bodyBelowThresholdFinishesInMemory(fields: [String: String]) throws {
        // Arrange
        let plan = try Self.plan(threshold: 4_096)
        let observer = RecordingObserver()
        let collector = ResponseCollector(observer: observer, destination: .spill(plan))
        let chunks = Self.chunks(count: 10, size: 300)

        // Act
        collector.received(head: try CollectorWorkload.response(fields: fields))
        chunks.forEach { collector.received(data: $0) }
        collector.finished(error: nil)

        // Assert
        guard case .some(.response(let response)) = observer.completion, case .memory(let bytes) = response.body else {
            Issue.record("expected an in-memory body, got \(String(describing: observer.completion))")
            return
        }
        #expect(bytes == Array(chunks.joined()))
        #expect(FileManager.default.fileExists(atPath: plan.partial.path(percentEncoded: false)) == false)
    }

    /// A body of declared length is held in the buffer reserved for it, whose capacity never changes while every
    /// declared byte arrives.
    @Test func declaredBodyIsHeldInItsReservedBufferWithoutRegrowth() {
        // Arrange
        var held = HeldBody(declared: .exact(3_000), limit: SpillLocation.threshold)
        let reserved = Self.capacity(of: held)
        let chunks = Self.chunks(count: 10, size: 300)

        // Act
        chunks.forEach { held.append($0) }

        // Assert
        #expect(reserved.map { $0 >= 3_000 } == true)
        #expect(Self.capacity(of: held) == reserved)
        #expect(held.joined() == Array(chunks.joined()))
    }

    /// A body without a declared length is held as the chunks it arrived in, with no contiguous buffer until it is
    /// joined.
    @Test func undeclaredBodyIsHeldAsDeliveredChunks() {
        // Arrange
        var held = HeldBody(declared: .unknown, limit: SpillLocation.threshold)
        let chunks = Self.chunks(count: 10, size: 300)

        // Act
        chunks.forEach { held.append($0) }

        // Assert
        guard case .chunks(let stored, let byteCount) = held else {
            Issue.record("expected chunks, got a reserved buffer")
            return
        }
        #expect(stored == chunks)
        #expect(byteCount == 3_000)
        #expect(held.joined() == Array(chunks.joined()))
    }

    /// A declared length too large to reserve before any byte arrived, or one URLSession decodes into another size,
    /// is held as chunks.
    @Test(arguments: [DeclaredLength.exact(SpillLocation.threshold + 1), .encoded(100), .unknown])
    func lengthThatCannotBeReservedIsHeldAsChunks(declared: DeclaredLength) {
        // Arrange
        let limit = SpillLocation.threshold

        // Act
        let held = HeldBody(declared: declared, limit: limit)

        // Assert
        #expect(Self.capacity(of: held) == nil)
    }

    /// `Content-Length` is exact without `Content-Encoding` or with `identity`, encoded with any other coding, and
    /// unknown when absent or malformed.
    @Test func declaredLengthReadsContentLengthAndEncoding() {
        // Arrange
        let heads: [[String: String]] = [
            ["Content-Length": "42"], ["Content-Length": "42", "Content-Encoding": "identity"],
            ["content-length": "42", "content-encoding": "br"], [:], ["Content-Length": "-1"], ["Content-Length": "4x"],
        ]

        // Act
        let lengths = heads.map { fields in
            DeclaredLength(head: ResponseHead(status: 200, headers: ResponseHeaders(fields: fields.map { ResponseHeaders.Field(name: $0.key, value: $0.value) })))
        }

        // Assert
        #expect(lengths == [.exact(42), .exact(42), .encoded(42), .unknown, .unknown, .unknown])
    }

    /// A `/sync` body that arrives after the logout journal's wipe moved the account directory to its tombstone (EI 1.11)
    /// cannot be spilled: the response fails as an unwritable destination, and neither `accounts/<key>/` nor its
    /// `staging/spill/` comes back, since only the store's creation makes the account directory (backbone 3.1).
    @Test func spillAfterTheWipeRetiredTheAccountDirectoryFailsAndCreatesNothing() throws {
        // Arrange
        let accounts = try TestScratch.newFolder(named: "accounts")
        let directory = accounts.appending(path: "0123456789abcdef0123456789abcdef", directoryHint: .isDirectory)
        let spill = directory.appending(path: "staging/spill", directoryHint: .isDirectory)
        let plan = SpillPlan(threshold: 1_024, partial: spill.appending(path: "sync.json.partial"), complete: spill.appending(path: "sync.json"))
        let observer = RecordingObserver()
        let collector = ResponseCollector(observer: observer, destination: .spill(plan))

        // Act
        collector.received(head: try CollectorWorkload.response(fields: ["Content-Length": "4096"]))
        Self.chunks(count: 8, size: 512).forEach { collector.received(data: $0) }
        collector.finished(error: nil)
        let failure: TransportErrorCode? =
            switch observer.completion {
            case .some(.failed(let code, _)): code
            case .some(.response), .some(.cancelled), .none: nil
            }

        // Assert
        #expect(failure == .destinationUnwritable)
        #expect(try FileManager.default.contentsOfDirectory(atPath: accounts.path(percentEncoded: false)) == [])
    }

    /// A spill plan in a fresh scratch folder.
    private static func plan(threshold: Int) throws -> SpillPlan {
        let folder = try TestScratch.newFolder(named: "spill")
        return SpillPlan(threshold: threshold, partial: folder.appending(path: "sync.json.partial"), complete: folder.appending(path: "sync.json"))
    }

    /// `count` chunks of `size` bytes, each filled with its own byte value.
    private static func chunks(count: Int, size: Int) -> [Data] {
        (0..<count).map { Data(repeating: UInt8(truncatingIfNeeded: $0 + 1), count: size) }
    }

    /// The capacity of a reserved held body, `nil` for a chunked one.
    private static func capacity(of held: HeldBody) -> Int? {
        switch held {
        case .reserved(let bytes): bytes.capacity
        case .chunks: nil
        }
    }

    /// Every byte of the spilled body the observer received.
    private static func spilledBytes(of observer: RecordingObserver) throws -> [UInt8] {
        guard case .some(.response(let response)) = observer.completion, case .source(let source) = response.body else {
            throw ResponseCollectorTestError.notSpilled(String(describing: observer.completion))
        }
        return try source.read(0..<source.byteCount)
    }
}

/// Why a test could not read the collector's outcome.
private enum ResponseCollectorTestError: Error {
    /// The body did not finish as a spill file.
    case notSpilled(String)
}
