import FabricAPI
import FabricCore
import FabricProtocol
import FabricSync
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// A file sent as it is goes through the same location check as a picture or a video (ES 1.5.7, AA 7.7): staging output
/// becomes a send's upload only through `LocationGate`, which picks the check by the file's bytes, so a program's file
/// (agent access, which cannot export a video without its location) and the composer's file branch cannot send a
/// located video, recording or picture by calling it a file.
@Suite(.scratchDirectory) struct StagedFileLocationTests {
    /// Each file, staged as an agent's transfer and as the user's file, is sent unchanged or refused as `refusal` says.
    @Test(arguments: StagedFileCase.all)
    func fileIsSentOnlyWhenItsBytesCarryNoLocation(_ sample: StagedFileCase) async throws {
        // Arrange
        let scratch = try TestScratch.newFolder(named: "staged-file")
        let staging = AccountFolder(["staging"], in: scratch)
        let staged = try StagingWriter.stage(MemoryByteSource(data: sample.bytes), in: staging, census: .standalone())
        let original = scratch.appending(path: sample.name)
        try sample.bytes.write(to: original)
        let preparer = AttachmentPreparer(staging: staging, mediaConfig: .unknown(.notYetLoaded))

        // Act
        let fromAgent = await Self.prepared(preparer, .staged(staged), name: sample.name)
        let fromComposer = await Self.prepared(preparer, .file(original), name: sample.name)
        let left = try FileManager.default.contentsOfDirectory(atPath: staging.url.path(percentEncoded: false))

        // Assert
        for (source, outcome) in [("agent", fromAgent), ("composer", fromComposer)] {
            switch (outcome, sample.refusal) {
            case (.success(let prepared), nil):
                #expect(try AttachmentPreparerTests.decrypt(prepared.content, in: staging) == sample.bytes, "\(sample.name) from the \(source)")
            case (.failure(let failure), let refusal?):
                #expect(failure == refusal, "\(sample.name) from the \(source)")
            default:
                Issue.record("\(sample.name) from the \(source): expected \(String(describing: sample.refusal)), got \(outcome)")
            }
        }
        if sample.refusal != nil {
            #expect(left == [staged.file.url.lastPathComponent], "only the agent's own staged source may stay")
        }
    }

    /// The preparation of `source` as a file, or why it failed.
    static func prepared(
        _ preparer: AttachmentPreparer, _ source: PreparationSource, name: String
    ) async -> Result<PreparedAttachment, AttachmentPreparationFailure> {
        do {
            return .success(try await preparer.prepareFile(source, name: name))
        } catch {
            return .failure(error)
        }
    }
}

/// A file and what must become of it when sent as a file (nil: sent unchanged).
struct StagedFileCase: Sendable, CustomTestStringConvertible {
    /// Its name.
    let name: String
    /// Its bytes.
    let bytes: Data
    /// Its refusal, or nil.
    let refusal: AttachmentPreparationFailure?

    var testDescription: String { name }

    /// An ISO base media file of a `ftyp` box and a `moov` box holding `udta`.
    static func movie(location: Bool) -> Data {
        func box(_ type: [UInt8], _ content: [UInt8]) -> [UInt8] {
            bigEndian32(UInt32(content.count + 8)) + type + content
        }
        let position = Array("+51.4780+013.4092+432.100/".utf8)
        let udta = location ? box([0xA9, 0x78, 0x79, 0x7A], bigEndian16(UInt16(position.count)) + [0x15, 0xC7] + position) : []
        return Data(box(Array("ftyp".utf8), Array("mp42".utf8) + [0, 0, 0, 0] + Array("mp42".utf8)) + box(Array("moov".utf8), box(Array("udta".utf8), udta)))
    }

    /// Every case.
    static let all: [StagedFileCase] = [
        StagedFileCase(name: "notes.txt", bytes: Data("notes, with no location\n".utf8), refusal: nil),
        StagedFileCase(name: "clip.mp4", bytes: movie(location: false), refusal: nil),
        StagedFileCase(name: "located.mp4", bytes: movie(location: true), refusal: .locationNotRemovable),
        StagedFileCase(name: "tagged.mp3", bytes: Data(Array("ID3".utf8) + [4, 0, 0, 0, 0, 0, 0] + [UInt8](repeating: 0, count: 64)), refusal: .locationNotCheckable),
        StagedFileCase(name: "song.ogg", bytes: Data(Array("OggS".utf8) + [UInt8](repeating: 0, count: 64)), refusal: .locationNotCheckable),
        StagedFileCase(name: "photo.png", bytes: LocationCase.evidence.make(), refusal: .locationNotRemovable),
    ]
}
