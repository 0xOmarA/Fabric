import FabricAPI
import FabricCore
import FabricCrypto
import FabricJSON
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Synchronization
import Testing

/// What `LocationGate` reads to admit a staged file (ES 1.5.7): a plain file costs one read of its signature whatever
/// its size, while a picture or a video is read whole, as its check needs.
@Suite(.scratchDirectory) struct LocationGateReadTests {
    /// A 4 MiB plain file declared a file is admitted after reading only its first 32 bytes; a JPEG and an MPEG-4 file
    /// of the same size declared files are read whole (their hash checked and their bytes walked), so calling a picture
    /// or a video a file does not skip its check.
    @Test(arguments: GateReadCase.allCases)
    func gateReadsAPlainFileOnlyToItsSignature(_ sample: GateReadCase) throws {
        // Arrange
        let scratch = try TestScratch.newFolder(named: "gate-read")
        let staging = AccountFolder(["staging"], in: scratch)
        let staged = try StagingWriter.stage(MemoryByteSource(data: sample.bytes), in: staging, census: .standalone())
        let read = ReadCount()

        // Act
        let admitted = try? LocationGate.admit(staged, as: .file) { url throws(AttachmentRangeFailure) in
            do {
                return CountingBytes(source: try FileByteSource(url: url), read: read)
            } catch {
                throw .unreadable
            }
        }

        // Assert
        #expect(admitted != nil)
        switch sample {
        case .plain: #expect(read.bytes == 32)
        case .jpeg, .movie: #expect(read.bytes >= sample.bytes.count)
        }
    }
}

/// The bytes read so far.
final class ReadCount: Sendable {
    /// The count.
    private let count = Mutex(0)

    /// The bytes read so far.
    var bytes: Int { count.withLock { $0 } }

    /// Adds `bytes` read.
    func add(_ bytes: Int) {
        count.withLock { $0 += bytes }
    }
}

/// A byte source that counts the bytes read from it.
struct CountingBytes: JSONByteSource {
    /// The bytes.
    let source: FileByteSource
    /// The running count.
    let read: ReadCount

    var byteCount: Int { source.byteCount }

    func read(_ range: Range<Int>) throws(JSONByteSourceError) -> [UInt8] {
        read.add(range.count)
        return try source.read(range)
    }
}

/// A 4 MiB file of one kind, carrying no location.
enum GateReadCase: Sendable, CaseIterable, CustomTestStringConvertible {
    /// Text.
    case plain
    /// A JPEG: its start of image, then filler in a comment-free body.
    case jpeg
    /// An MPEG-4 file: `ftyp`, then one `mdat` box.
    case movie

    /// The size.
    static let size = 4 << 20

    /// The file's bytes.
    var bytes: Data {
        switch self {
        case .plain:
            return Data(repeating: 0x61, count: Self.size)
        case .jpeg:
            return Data([0xFF, 0xD8, 0xFF, 0xDB] + [UInt8](repeating: 0x11, count: Self.size - 6) + [0xFF, 0xD9])
        case .movie:
            let ftyp: [UInt8] = [0, 0, 0, 16] + Array("ftypmp42".utf8) + [0, 0, 0, 0]
            let length = UInt32(Self.size - ftyp.count)
            return Data(ftyp + [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: length >> $0) } + Array("mdat".utf8)
                + [UInt8](repeating: 0, count: Int(length) - 8))
        }
    }

    var testDescription: String {
        switch self {
        case .plain: "plain file"
        case .jpeg: "JPEG"
        case .movie: "MPEG-4"
        }
    }
}
