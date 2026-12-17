import FabricAPI
import FabricCore
import FabricSync
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// Check the output of the generic file branch by content, including mislabeled media.
@Suite(.scratchDirectory) struct StagedFileLocationTests {
    @Test(arguments: StagedFileCase.all)
    func fileIsSentOnlyWhenItsBytesCarryNoLocation(_ sample: StagedFileCase) async throws {
        let scratch = try TestScratch.newFolder(named: "staged-file")
        let staging = AccountFolder(["staging"], in: scratch)
        let original = scratch.appending(path: sample.name)
        try sample.bytes.write(to: original)
        let preparer = AttachmentPreparer(staging: staging, mediaConfig: .unknown(.notYetLoaded))

        do {
            let prepared = try await preparer.prepareFile(original, name: sample.name)
            #expect(sample.refusal == nil)
            #expect(try AttachmentPreparerTests.decrypt(prepared.content, in: staging) == sample.bytes)
        } catch let failure as AttachmentPreparationFailure {
            #expect(failure == sample.refusal)
            #expect(try FileManager.default.contentsOfDirectory(atPath: staging.url.path(percentEncoded: false)).isEmpty)
        }
    }
}

/// A file and what must become of it when sent as a file (nil: sent unchanged).
struct StagedFileCase: Sendable, CustomTestStringConvertible {
    /// Its name.
    let name: String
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
