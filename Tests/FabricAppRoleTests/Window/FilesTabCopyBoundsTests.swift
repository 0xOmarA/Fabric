import AppKit
import FabricAPI
import FabricAppRole
import FabricCore
import FabricStrings
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// Copy Image and Open in the production window keep to the received-media bounds (hostile-input audit B4, B5): a
/// picture whose header states more pixels than Fabric decodes is not copied and the person is told it is too large to
/// copy, and a file the server serves far over the size its message declared is not kept and the person is told so.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct FilesTabCopyBoundsTests {
    /// A black-and-white PNG of `width` × `height` whose pixels are all zero: a few kilobytes whose header states a pixel
    /// count far past the decode cap.
    static func pngBomb(width: Int, height: Int) throws -> [UInt8] {
        let raw = Data(count: (width / 8 + 1) * height)
        let deflated = try (raw as NSData).compressed(using: .zlib) as Data
        let adler = UInt32(1) | (UInt32(raw.count % 65_521) << 16)
        let stream = [0x78, 0x01] + [UInt8](deflated) + bigEndian(adler)
        let header = bigEndian(UInt32(width)) + bigEndian(UInt32(height)) + [1, 0, 0, 0, 0]
        return [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A] + chunk("IHDR", header) + chunk("IDAT", stream) + chunk("IEND", [])
    }

    /// One PNG chunk.
    private static func chunk(_ type: String, _ payload: [UInt8]) -> [UInt8] {
        let typed = Array(type.utf8) + payload
        return bigEndian(UInt32(payload.count)) + typed + bigEndian(crc32(typed))
    }

    /// `value` as four big-endian bytes.
    private static func bigEndian(_ value: UInt32) -> [UInt8] {
        [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: value >> $0) }
    }

    /// The CRC-32 of `bytes`, as PNG chunks carry it.
    private static func crc32(_ bytes: [UInt8]) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in bytes {
            crc ^= UInt32(byte)
            for _ in 0..<8 {
                crc = crc & 1 == 1 ? (crc >> 1) ^ 0xEDB8_8320 : crc >> 1
            }
        }
        return ~crc
    }

    /// The beach photo's server serves `bytes`; Copy Image on it fills the window's pasteboard or tells the person.
    static func copyBeach(serving bytes: [UInt8]) async throws -> (copied: Bool, told: [String]) {
        let open = try await OpenWindow.launch(rooms: 2, extra: FilesTabCompositionTests.media) { scene, _ in
            scene.transport.answer(.get, pathPrefix: "/_matrix/client/v1/media/download/fabric.test/beach", status: 200, bytes: bytes)
            scene.transport.answer(.get, pathPrefix: "/_matrix/media/v3/download/fabric.test/beach", status: 200, bytes: bytes)
        }
        let tab = try await FilesTabActionsTests.showFilesTab(in: open, count: 3)
        let board = FilesTabActionsTests.pasteboard()
        defer { board.releaseGlobally() }
        open.window.pane.pasteboard = board
        let prompts = open.scene.prompts
        let pressed = FilesTabActionsTests.perform(L10n.filesTabCopyImage(), on: try EventId("$beach:fabric.test"), in: tab)
        await open.scene.settle { board.canReadObject(forClasses: [NSImage.self]) || !prompts.informations.isEmpty }
        let copied = board.canReadObject(forClasses: [NSImage.self])
        let told = prompts.informations
        await open.close()
        #expect(pressed)
        return (copied, told)
    }

    /// The photo's bytes are a PNG whose header states 20,000 × 10,001 pixels (24 KB, within its declared 1,234 bytes and
    /// the slack): nothing reaches the pasteboard and the person is told the picture is too large to copy.
    @Test func copyImageOfAPicturePastTheDecodeCapCopiesNothingAndSaysSo() async throws {
        // Arrange
        let bomb = try Self.pngBomb(width: 20_000, height: 10_001)

        // Act
        let (copied, told) = try await Self.copyBeach(serving: bomb)

        // Assert
        #expect(!copied)
        #expect(told == [L10n.mediaCopyTooLarge()])
    }

    /// The photo declares 1,234 bytes and its server serves 2 MiB: nothing reaches the pasteboard and the person is told
    /// the file is larger than its message said.
    @Test func copyImageOfAFileFarOverItsDeclaredSizeSaysSo() async throws {
        // Arrange
        let oversized = [UInt8](repeating: 0, count: 2 << 20)

        // Act
        let (copied, told) = try await Self.copyBeach(serving: oversized)

        // Assert
        #expect(!copied)
        #expect(told == [L10n.mediaOpenLargerThanDeclared()])
    }
}
