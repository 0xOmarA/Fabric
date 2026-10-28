import FabricMCPRelay
import FabricTestScratch
import Foundation
import Synchronization
import Testing

extension FabricMCPRelaySuite {
    /// The bridge's `FileInput` transfers (agent access 3.2 step 6, 7.7): stat and read go through the descriptor
    /// opened with `O_NOFOLLOW` and `O_NONBLOCK`, so what is checked is what is read and no path can make the bridge
    /// wait, and a read takes one chunk per call.
    @Suite struct FileTransferTests {
        /// The parts of a whole read, collected, or the refusal of its open.
        private static func read(_ path: URL, expected: FileStat, maxBytes: Int64) -> [FileReadPart] {
            switch PosixRelayFiles().open(path.path(percentEncoded: false), expected: expected, maxBytes: maxBytes) {
            case .refused(let reason):
                return [.refused(reason)]
            case .opened(let reader):
                defer { reader.close() }
                return drain(reader)
            }
        }

        /// Every part a reader gives until its end or refusal.
        private static func drain(_ reader: any RelayFileReader) -> [FileReadPart] {
            var parts: [FileReadPart] = []
            while true {
                let part = reader.next(chunkBytes: 1_000)
                parts.append(part)
                guard case .chunk = part else {
                    return parts
                }
            }
        }

        /// The stat of a file that must exist.
        private static func stat(of file: URL) throws -> FileStat {
            guard case .found(let stat) = PosixRelayFiles().stat(file.path(percentEncoded: false)) else {
                throw FileTransferSetupFailure.noStat(file.path(percentEncoded: false))
            }
            return stat
        }

        /// A regular file is found with its size and a resolved path naming the same file; a symbolic link as the last
        /// component, a folder and a missing path are refused with their closed reasons.
        @Test func statFindsRegularFilesOnlyThroughTheOpenDescriptor() throws {
            // Arrange
            let folder = try TestScratch.newFolder(named: "transfers")
            let file = folder.appending(path: "photo.jpg")
            try Data(repeating: 7, count: 2_500).write(to: file)
            let link = folder.appending(path: "link.jpg")
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
            let files = PosixRelayFiles()

            // Act
            let found = files.stat(file.path(percentEncoded: false))
            let linked = files.stat(link.path(percentEncoded: false))
            let directory = files.stat(folder.path(percentEncoded: false))
            let missing = files.stat(folder.appending(path: "none").path(percentEncoded: false))

            // Assert
            guard case .found(let stat) = found else {
                Issue.record("the regular file was not found: \(found)")
                return
            }
            #expect(stat.size == 2_500)
            #expect(stat.resolvedPath == file.resolvingSymlinksInPath().path(percentEncoded: false))
            #expect(linked == .refused(.notRegular))
            #expect(directory == .refused(.notRegular))
            #expect(missing == .refused(.notFound))
        }

        /// A read of the file the user allowed streams exactly its bytes and its size; a file changed since its stat,
        /// and one over the bound, are refused without a byte.
        @Test func readStreamsTheAllowedFileAndRefusesAChangedOrLargerOne() throws {
            // Arrange
            let folder = try TestScratch.newFolder(named: "transfers")
            let file = folder.appending(path: "notes.txt")
            let bytes = Data((0..<4_321).map { UInt8($0 % 256) })
            try bytes.write(to: file)
            let stat = try Self.stat(of: file)
            let changed = folder.appending(path: "changed.txt")
            try bytes.write(to: changed)
            let before = try Self.stat(of: changed)
            try (bytes + Data([1])).write(to: changed)

            // Act
            let parts = Self.read(file, expected: stat, maxBytes: 10_000)
            let refusedChange = Self.read(changed, expected: before, maxBytes: 10_000)
            let refusedSize = Self.read(file, expected: stat, maxBytes: 4_000)

            // Assert
            let streamed = parts.reduce(into: Data()) { total, part in
                if case .chunk(let chunk) = part {
                    total.append(chunk)
                }
            }
            #expect(streamed == bytes)
            #expect(parts.last == .end(size: 4_321))
            #expect(parts.filter { if case .chunk = $0 { true } else { false } }.count == 5)
            #expect(refusedChange == [.refused(.changed)])
            #expect(refusedSize == [.refused(.tooLarge)])
        }

        /// A FIFO with no writer and a character device are refused as not regular, at once: the open never waits for
        /// a peer, so a `FileInput` path naming a FIFO cannot hold the bridge (an open without `O_NONBLOCK` would wait
        /// here for a writer that never comes).
        @Test func fifoAndDevicePathsAreRefusedWithoutWaiting() async throws {
            // Arrange
            let folder = try TestScratch.newFolder(named: "transfers")
            let fifo = folder.appending(path: "pipe")
            let made = try Self.makeFIFO(at: fifo)
            let regular = folder.appending(path: "regular.txt")
            try Data("x".utf8).write(to: regular)
            let anyStat = try Self.stat(of: regular)
            let files = PosixRelayFiles()
            let writer = FIFOWriter(fifo)
            defer { writer.close() }

            // Act
            let (fifoStat, fifoOpen) = await withTaskCancellationHandler {
                (files.stat(fifo.path(percentEncoded: false)), files.open(fifo.path(percentEncoded: false), expected: anyStat, maxBytes: 1_000))
            } onCancel: {
                writer.open()
            }
            let deviceStat = files.stat("/dev/null")

            // Assert
            #expect(made == 0)
            #expect(fifoStat == .refused(.notRegular))
            guard case .refused(let reason) = fifoOpen else {
                Issue.record("a FIFO was opened for reading")
                return
            }
            #expect(reason == .notRegular)
            #expect(deviceStat == .refused(.notRegular))
        }

        /// A read takes one chunk per call: bytes appended after the first chunk was read are seen by the later calls,
        /// so the file that grew past its allowed size is `changed`, which a read that took the whole file at its
        /// open could not notice.
        @Test func readTakesOneChunkPerCallSoAFileThatGrowsMidReadIsChanged() throws {
            // Arrange
            let folder = try TestScratch.newFolder(named: "transfers")
            let file = folder.appending(path: "growing.bin")
            try Data(repeating: 3, count: 3_000).write(to: file)
            let stat = try Self.stat(of: file)
            guard case .opened(let reader) = PosixRelayFiles().open(file.path(percentEncoded: false), expected: stat, maxBytes: 10_000)
            else {
                Issue.record("the file was not opened")
                return
            }
            defer { reader.close() }

            // Act
            let first = reader.next(chunkBytes: 1_000)
            let appender = try FileHandle(forWritingTo: file)
            try appender.seekToEnd()
            try appender.write(contentsOf: Data(repeating: 4, count: 10))
            try appender.close()
            let rest = Self.drain(reader)

            // Assert
            #expect(first == .chunk(Data(repeating: 3, count: 1_000)))
            #expect(rest.count == 3)
            #expect(rest.last == .refused(.changed))
        }

        /// Makes a FIFO with `mkfifo(1)`; answers its exit status.
        private static func makeFIFO(at url: URL) throws -> Int32 {
            let process = Process()
            process.executableURL = URL(filePath: "/usr/bin/mkfifo")
            process.arguments = [url.path(percentEncoded: false)]
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus
        }
    }
}

/// The write end of a FIFO, opened only when a test that timed out has to free a reader blocked in `open`: a writer
/// lets every waiting and later open of the FIFO return, so a run whose open wrongly waits still ends.
final class FIFOWriter: Sendable {
    /// The FIFO.
    private let fifo: URL
    /// The write end, once opened.
    private let handle = Mutex<FileHandle?>(nil)

    /// A writer for `fifo`, not opened yet.
    init(_ fifo: URL) {
        self.fifo = fifo
    }

    /// Opens the write end and keeps it open.
    func open() {
        let opened = FileHandle(forWritingAtPath: fifo.path(percentEncoded: false))
        handle.withLock { $0 = opened }
    }

    /// Closes the write end, if it was opened.
    func close() {
        handle.withLock { handle in
            try? handle?.close()
            handle = nil
        }
    }
}

/// A file transfer test could not prepare its files.
enum FileTransferSetupFailure: Error {
    /// A file that was just written could not be stat'ed.
    case noStat(String)
}
