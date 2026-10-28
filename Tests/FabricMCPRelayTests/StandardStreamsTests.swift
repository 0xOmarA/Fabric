import FabricMCPRelay
import FabricTestScratch
import Foundation
import Testing

extension FabricMCPRelaySuite {
    /// The relay's own streams (agent access 3.2): a read never hands the pump more than the one chunk it asked for,
    /// even when stdin is a regular file, whose whole content would otherwise be available at once.
    @Suite struct StandardStreamsTests {
        /// A regular file as stdin is read in pieces of at most the asked count, which together are the file, and
        /// then answers end of input.
        @Test func regularFileInputIsReadNoMoreThanTheAskedCountAtATime() async throws {
            // Arrange
            let folder = try TestScratch.newFolder(named: "stdin")
            let file = folder.appending(path: "input")
            let bytes = Data((0..<2_500).map { UInt8($0 % 251) })
            try bytes.write(to: file)
            let handle = try FileHandle(forReadingFrom: file)
            defer { try? handle.close() }
            let streams = StandardStreams(input: handle)

            // Act
            var reads: [Data] = []
            while let read = await streams.read(maximum: 1_000) {
                reads.append(read)
            }

            // Assert
            #expect(reads.map(\.count) == [1_000, 1_000, 500])
            #expect(reads.reduce(into: Data()) { $0.append($1) } == bytes)
        }
    }
}
