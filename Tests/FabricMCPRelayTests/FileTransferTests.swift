import FabricMCPRelay
import FabricTestScratch
import Foundation
import Testing

extension FabricMCPRelaySuite {
    /// The bridge's `FileInput` transfers (agent access 3.2 step 6, 7.7): stat and read go through the descriptor
    /// opened with `O_NOFOLLOW`, so what is checked is what is read.
    @Suite struct FileTransferTests {
        /// The parts of a read, collected.
        private static func read(_ path: URL, expected: FileStat, maxBytes: Int64) async -> [FileReadPart] {
            var parts: [FileReadPart] = []
            for await part in PosixRelayFiles().read(path.path(percentEncoded: false), expected: expected, maxBytes: maxBytes, chunkBytes: 1_000) {
                parts.append(part)
            }
            return parts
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
        @Test func readStreamsTheAllowedFileAndRefusesAChangedOrLargerOne() async throws {
            // Arrange
            let folder = try TestScratch.newFolder(named: "transfers")
            let file = folder.appending(path: "notes.txt")
            let bytes = Data((0..<4_321).map { UInt8($0 % 256) })
            try bytes.write(to: file)
            guard case .found(let stat) = PosixRelayFiles().stat(file.path(percentEncoded: false)) else {
                Issue.record("no stat")
                return
            }
            let changed = folder.appending(path: "changed.txt")
            try bytes.write(to: changed)
            guard case .found(let before) = PosixRelayFiles().stat(changed.path(percentEncoded: false)) else {
                Issue.record("no stat")
                return
            }
            try (bytes + Data([1])).write(to: changed)

            // Act
            let parts = await Self.read(file, expected: stat, maxBytes: 10_000)
            let refusedChange = await Self.read(changed, expected: before, maxBytes: 10_000)
            let refusedSize = await Self.read(file, expected: stat, maxBytes: 4_000)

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
    }
}
