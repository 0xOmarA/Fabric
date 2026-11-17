import FabricProtocol
import FabricStrings
import Foundation
import Testing

@testable import FabricUI

/// A file card's kind line says what kind of file it really is (hostile-input audit A5): the extension in capitals for an
/// ordinary file, the system's name for a file macOS would run with "Can run on this Mac", and both types when the
/// declared one differs from the name's.
struct FileCardKindLineTests {
    /// The four lines.
    @Test func kindLineSaysWhatTheFileReallyIs() throws {
        // Arrange
        let pdf = DeclaredMimeType.hint(try MIMEType("application/pdf"))
        let png = DeclaredMimeType.hint(try MIMEType("image/png"))

        // Act
        let ordinary = TimelineRowLines.fileKindLine(name: "report.pdf", declared: pdf)
        let runs = TimelineRowLines.fileKindLine(name: "Q3 report .terminal", declared: pdf)
        let differs = TimelineRowLines.fileKindLine(name: "report.pdf", declared: png)
        let bare = TimelineRowLines.fileKindLine(name: "README", declared: .absent)

        // Assert
        #expect(ordinary == "PDF")
        #expect(runs.hasSuffix("· Can run on this Mac"), "\(runs)")
        #expect(runs != "TERMINAL")
        #expect(differs.contains("· Sent as "), "\(differs)")
        #expect(bare == L10n.timelineFileKind())
    }
}
