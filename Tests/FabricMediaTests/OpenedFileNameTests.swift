import FabricMedia
import FabricProtocol
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// The name a received file is handed to the system under (`OpenedFileName`): what its bytes are decides its extension,
/// and Save's suggestion takes the message's declared type before any byte arrives, never one macOS would run.
@Suite(.scratchDirectory)
struct OpenedFileNameTests {
    /// A PNG's and a PDF's bytes, and text that is neither.
    enum Bytes: String, CaseIterable, Sendable {
        /// A picture.
        case png
        /// A document.
        case pdf
        /// Plain text.
        case text

        /// The bytes.
        var data: Data {
            switch self {
            case .png: ImageFixtures.png(width: 4, height: 3)
            case .pdf: Data("%PDF-1.4\n1 0 obj << >> endobj\ntrailer << >>\n%%EOF\n".utf8)
            case .text: Data("notes of the meeting".utf8)
            }
        }
    }

    /// Each sent name and bytes, and the name the system gets.
    static let cases: [(sent: String, bytes: Bytes, handed: String)] = [
        ("IMG_0042", .png, "IMG_0042.png"),
        ("harbour.png", .png, "harbour.png"),
        ("photo.txt", .png, "photo.txt.png"),
        ("report.dat", .pdf, "report.pdf"),
        ("report", .pdf, "report.pdf"),
        ("notes.txt", .text, "notes.txt"),
        ("notes", .text, "notes"),
    ]

    /// The bytes decide the extension: none or a meaningless one is replaced, a fitting one kept, another type's kept
    /// with the right one after it, and bytes recognised as neither picture nor PDF leave the name as sent.
    @Test(arguments: Self.cases.indices)
    func theBytesGiveTheHandedFileItsExtension(_ index: Int) throws {
        // Arrange
        let sample = Self.cases[index]
        let url = try TestScratch.newFolder(named: "opened-\(index)").appending(path: "bytes", directoryHint: .notDirectory)
        try sample.bytes.data.write(to: url)

        // Act
        let handed = OpenedFileName.name(SafeFileName(untrusted: sample.sent, sniffedExtension: .unknown), contentsOf: url)

        // Assert
        #expect(handed.value == sample.handed, "\(sample.sent) of \(sample.bytes.rawValue) bytes")
    }

    /// Save's suggestion takes the declared type's extension by the same rule, and never one macOS runs, installs or
    /// mounts; without a declared type the name stays as sent.
    @Test(arguments: [
        ("IMG_0042", "image/png", "IMG_0042.png"), ("report.dat", "application/pdf", "report.pdf"), ("harbour.png", "image/png", "harbour.png"),
        ("installer.dat", "application/x-sh", "installer.dat"), ("disk.dat", "application/x-apple-diskimage", "disk.dat"), ("IMG_0042", "", "IMG_0042"),
    ])
    func saveSuggestsTheDeclaredTypesExtensionButNeverARunnableOne(sent: String, mimeType: String, suggested: String) throws {
        // Arrange
        let declared: DeclaredMimeType = mimeType.isEmpty ? .absent : .hint(try MIMEType(mimeType))

        // Act
        let name = OpenedFileName.suggested(SafeFileName(untrusted: sent, sniffedExtension: .unknown), declared: declared)

        // Assert
        #expect(name.value == suggested)
    }
}
