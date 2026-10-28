import FabricMCPRelay
import Foundation
import Synchronization
import Testing

extension FabricMCPRelaySuite {
    /// The pump's file transfers (agent access 3.2 step 6; CR-W12-67): file calls run off the pump, so a call that
    /// blocks never stops lines flowing, and a read takes its next chunk only after the previous one left the process,
    /// so the bridge holds one 256 KiB file chunk at most.
    @Suite struct PumpFileTransferTests {
        /// While a stat blocks in the file system, the agent's line still reaches stdout; once the stat returns its
        /// answer reaches the agent.
        @Test func linesFlowWhileAFileCallBlocks() async throws {
            // Arrange
            let files = BlockingFiles()
            let session = FakeSession()
            let terminal = FakeTerminal()
            let pump = makePump(ScriptedUpstream([.session(session)]), terminal, files: files)
            var sent = session.sent.makeAsyncIterator()
            var written = terminal.events.makeAsyncIterator()

            // Act
            async let exit = pump.run()
            session.push(.statFile(transfer: TransferID(7), path: "/blocked/path"))
            await files.entered.passed()
            session.push(.line(bytes: bytes("while-blocked"), settles: nil))
            await withTaskCancellationHandler {
                await outputReaches(terminal, &written, count: 14)
            } onCancel: {
                files.release()
            }
            let outputWhileBlocked = terminal.output
            files.release()
            let answer = await sentUntil(&sent) { if case .fileRefused = $0 { true } else { false } }.last
            terminal.endInput()
            let status = await exit

            // Assert
            #expect(outputWhileBlocked == bytes("while-blocked\n"))
            #expect(answer == .fileRefused(transfer: TransferID(7), reason: .notFound))
            #expect(status == .finished)
        }

        /// Each file chunk after the first is sent only after the session drained the one before it, the chunks carry
        /// the file's bytes in order and the read ends with its size.
        @Test func eachChunkWaitsForThePreviousToLeaveTheProcess() async throws {
            // Arrange
            let content = Data((0..<10).map { UInt8($0) })
            let files = ChunkedFiles(content: content, chunk: 3)
            let session = FakeSession()
            let terminal = FakeTerminal()
            let pump = makePump(ScriptedUpstream([.session(session)]), terminal, files: files)
            var sent = session.sent.makeAsyncIterator()
            let stat = FileStat(resolvedPath: "/f", device: 1, inode: 2, size: 10, modifiedSeconds: 0, modifiedNanoseconds: 0)

            // Act
            async let exit = pump.run()
            session.push(.readFile(transfer: TransferID(9), path: "/f", expected: stat, maxBytes: 100))
            _ = await sentUntil(&sent) { if case .fileEnd = $0 { true } else { false } }
            terminal.endInput()
            let status = await exit

            // Assert
            let chunks = session.drainedSends.compactMap { send -> (Data, Int)? in
                if case .fileChunk(_, let bytes) = send.frame { (bytes, send.drainsBefore) } else { nil }
            }
            #expect(chunks.map(\.0) == [Data([0, 1, 2]), Data([3, 4, 5]), Data([6, 7, 8]), Data([9])])
            #expect(zip(chunks, chunks.dropFirst()).allSatisfy { $1.1 > $0.1 })
            #expect(session.sentFrames.last == .fileEnd(transfer: TransferID(9), size: 10))
            #expect(status == .finished)
        }
    }
}

/// File access whose stat blocks its thread until the test releases it, as a stalled volume would. A test that times
/// out releases it too, so a pump that wrongly blocks on it is freed and the run ends.
final class BlockingFiles: RelayFiles, Sendable {
    /// Opened when a stat starts blocking.
    let entered = Gate()
    /// Signalled by the test to let the stat return.
    private let gate = DispatchSemaphore(value: 0)
    /// Whether the stat was released.
    private let released = Mutex(false)

    /// Blocks until released, then finds nothing.
    func stat(_ path: String) -> FileStatAnswer {
        entered.open()
        gate.wait()
        return .refused(.notFound)
    }

    /// Every open is refused.
    func open(_ path: String, expected: FileStat, maxBytes: Int64) -> FileOpening {
        .refused(.notFound)
    }

    /// Lets the blocked stat return, once.
    func release() {
        guard released.withLock({ released in
            defer { released = true }
            return !released
        }) else {
            return
        }
        gate.signal()
    }
}

/// File access over bytes in memory, read a fixed chunk per call whatever the pump asks for.
struct ChunkedFiles: RelayFiles {
    /// The file's bytes.
    let content: Data
    /// Bytes per call.
    let chunk: Int

    /// Nothing to stat.
    func stat(_ path: String) -> FileStatAnswer {
        .refused(.notFound)
    }

    /// A reader over the bytes.
    func open(_ path: String, expected: FileStat, maxBytes: Int64) -> FileOpening {
        .opened(MemoryReader(content: content, chunk: chunk))
    }
}

/// Reads bytes in memory a chunk per call.
final class MemoryReader: RelayFileReader, Sendable {
    /// The bytes.
    private let content: Data
    /// Bytes per call.
    private let chunk: Int
    /// Bytes given so far.
    private let offset = Mutex(0)

    /// A reader over `content`.
    init(content: Data, chunk: Int) {
        self.content = content
        self.chunk = chunk
    }

    /// The next chunk, or the end.
    func next(chunkBytes: Int) -> FileReadPart {
        offset.withLock { offset in
            guard offset < content.count else {
                return .end(size: Int64(content.count))
            }
            let end = min(content.count, offset + chunk)
            defer { offset = end }
            return .chunk(content.subdata(in: offset..<end))
        }
    }

    /// Nothing to close.
    func close() {}
}
