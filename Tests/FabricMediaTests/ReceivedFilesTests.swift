import FabricCore
import FabricMedia
import FabricProtocol
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// What makes a received file safe to hand on (hostile-input audit A5 and its media findings): the quarantine mark read
/// back from the written file, the warning a file's name and declared type earn, and the web content no viewer is given.
/// Nothing here opens another app or launches a file.
@Suite(.scratchDirectory)
struct ReceivedFilesTests {
    /// The mark's fixed time and origin.
    static let mark = ReceivedFileMark(now: { Date(timeIntervalSince1970: 1_763_000_000) })

    /// The quarantine properties the file at `url` carries, read afresh from the file system.
    static func quarantine(of url: URL) throws -> [String: Any]? {
        let fresh = URL(fileURLWithPath: url.path(percentEncoded: false))
        return try fresh.resourceValues(forKeys: [.quarantinePropertiesKey]).quarantineProperties
    }

    /// A written file carries the mark: Fabric as the agent and the mark's time, as `com.apple.quarantine`
    /// the system reads back; the attribute's text is the browsers' format.
    @Test func markWritesTheQuarantineAttribute() throws {
        // Arrange
        let file = try TestScratch.newFolder(named: "mark").appending(path: "a.pdf")
        try Data("%PDF".utf8).write(to: file)
        let before = try Self.quarantine(of: file)

        // Act
        try Self.mark.apply(to: file)
        let after = try #require(try Self.quarantine(of: file))

        // Assert
        #expect(before == nil)
        #expect(after["LSQuarantineAgentName"] as? String == ReceivedFileMark.agentName)
        #expect(Self.mark.attribute == "0081;\(String(1_763_000_000, radix: 16));Fabric;")
        #expect((after["LSQuarantineTimeStamp"] as? Date).map { abs($0.timeIntervalSince1970 - 1_763_000_000) < 1 } == true)
    }

    /// A file that is not there cannot be marked, and says so, so its caller hands nothing on.
    @Test func aMissingFileIsNotMarked() throws {
        // Arrange
        let missing = try TestScratch.newFolder(named: "mark").appending(path: "gone.pdf")

        // Act
        let failure = #expect(throws: MediaStorageFailure.self) { try Self.mark.apply(to: missing) }

        // Assert
        #expect(failure == .io)
    }

    /// One name and declared type, and the warning they must earn.
    struct WarningCase: Sendable, CustomTestStringConvertible {
        /// The file's untrusted name.
        let name: String
        /// The declared type, if any.
        let declared: String?
        /// Whether the file runs, its types differ, or nothing.
        let expected: Expected

        /// The expected warning, by its kind.
        enum Expected: Sendable {
            case runs, typeDiffers, none
        }

        /// The name and type, for the test's listing.
        var testDescription: String { "\(name) \(declared ?? "-")" }
    }

    /// Files macOS runs, installs or mounts warn whatever they declare; a declared type that disagrees with the name
    /// warns; an ordinary file whose type agrees, a generic declared type and a name without an extension do not.
    @Test(arguments: [
        WarningCase(name: "Q3 report .terminal", declared: "application/pdf", expected: .runs),
        WarningCase(name: "run.command", declared: nil, expected: .runs),
        WarningCase(name: "Setup.app", declared: nil, expected: .runs),
        WarningCase(name: "Installer.pkg", declared: "application/octet-stream", expected: .runs),
        WarningCase(name: "Disk.dmg", declared: nil, expected: .runs),
        WarningCase(name: "Do it.shortcut", declared: nil, expected: .runs),
        WarningCase(name: "Link.webloc", declared: nil, expected: .runs),
        WarningCase(name: "install.sh", declared: "text/plain", expected: .runs),
        WarningCase(name: "Script.scpt", declared: nil, expected: .runs),
        WarningCase(name: "report.pdf", declared: "image/png", expected: .typeDiffers),
        WarningCase(name: "photo.jpg", declared: "application/pdf", expected: .typeDiffers),
        WarningCase(name: "report.pdf", declared: "application/pdf", expected: .none),
        WarningCase(name: "photo.jpg", declared: "image/jpeg", expected: .none),
        WarningCase(name: "notes.txt", declared: "text/plain", expected: .none),
        WarningCase(name: "report.pdf", declared: "application/octet-stream", expected: .none),
        WarningCase(name: "report.pdf", declared: nil, expected: .none),
        WarningCase(name: "README", declared: "text/plain", expected: .none),
    ])
    func warningFollowsTheNameAndTheDeclaredType(_ testCase: WarningCase) throws {
        // Arrange
        let name = SafeFileName(untrusted: testCase.name, sniffedExtension: .unknown)
        let declared: DeclaredMimeType = try testCase.declared.map { .hint(try MIMEType($0)) } ?? .absent

        // Act
        let warning = ReceivedFileWarning.of(name: name, declared: declared)

        // Assert
        switch (testCase.expected, warning) {
        case (.runs, .runs?), (.typeDiffers, .typeDiffers?), (.none, nil): break
        default: Issue.record("\(testCase.testDescription): \(String(describing: warning))")
        }
    }

    /// Web content is recognised by its declared type, its extension or its first bytes, so an SVG or an HTML page sent
    /// as `photo.png` with `image/png` still is; a real PNG and plain text are not.
    @Test func webContentIsRecognisedHoweverItIsDressed() throws {
        // Arrange
        let folder = try TestScratch.newFolder(named: "web")
        let svg = folder.appending(path: "1")
        try Data("\u{FEFF}  <svg xmlns=\"http://www.w3.org/2000/svg\"><script>alert(1)</script></svg>".utf8).write(to: svg)
        let html = folder.appending(path: "2")
        try Data("\n<!DOCTYPE html><html><body>hi</body></html>".utf8).write(to: html)
        let xml = folder.appending(path: "3")
        try Data("<?xml version=\"1.0\"?><svg/>".utf8).write(to: xml)
        let png = folder.appending(path: "4")
        try Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 13]).write(to: png)
        let text = folder.appending(path: "5")
        try Data("a < b, and that is all".utf8).write(to: text)
        let photo = SafeFileName(untrusted: "photo.png", sniffedExtension: .unknown)
        let pngType = DeclaredMimeType.hint(try MIMEType("image/png"))

        // Act
        let found = [svg, html, xml, png, text].map { WebContentCheck.isWebContent($0, name: photo, declared: pngType) }
        let byType = WebContentCheck.isWebContent(png, name: photo, declared: .hint(try MIMEType("image/svg+xml")))
        let byName = WebContentCheck.isWebContent(png, name: SafeFileName(untrusted: "page.HTML", sniffedExtension: .unknown), declared: .absent)

        // Assert
        #expect(found == [true, true, true, false, false])
        #expect(byType)
        #expect(byName)
    }
}
