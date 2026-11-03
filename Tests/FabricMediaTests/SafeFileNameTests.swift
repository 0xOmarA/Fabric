import FabricMedia
import FabricProtocol
import Testing

/// Safe leaf names from untrusted text (ES 1.5.9, C61).
struct SafeFileNameTests {
    /// One untrusted name and the safe name it must become.
    struct Case: Sendable, CustomTestStringConvertible {
        /// The untrusted text.
        let untrusted: String
        /// The sniffed fallback extension.
        let sniffed: SniffedExtension
        /// The expected safe name.
        let expected: String

        /// The test's label.
        var testDescription: String { expected }
    }

    /// Paths, control and bidirectional characters, leading dots and spaces are removed, decomposed text is
    /// normalised to NFC, and what is left empty becomes `file` with the sniffed extension.
    @Test(arguments: [
        Case(untrusted: "../../etc/passwd", sniffed: .unknown, expected: "passwd"),
        Case(untrusted: "C:\\Users\\me\\report.pdf", sniffed: .known("pdf"), expected: "report.pdf"),
        Case(untrusted: "invoice\u{202E}fdp.exe", sniffed: .known("exe"), expected: "invoicefdp.exe"),
        Case(untrusted: "a\u{2066}b\u{200F}c\u{061C}.txt", sniffed: .unknown, expected: "abc.txt"),
        Case(untrusted: "tab\there\u{0007}.png", sniffed: .known("png"), expected: "tabhere.png"),
        Case(untrusted: " . .hidden", sniffed: .unknown, expected: "hidden"),
        Case(untrusted: "Cafe\u{0301}.jpg", sniffed: .known("jpeg"), expected: "Caf\u{00E9}.jpg"),
        Case(untrusted: "", sniffed: .known("png"), expected: "file.png"),
        Case(untrusted: "folder/", sniffed: .unknown, expected: "file"),
        Case(untrusted: "...", sniffed: .known("gif"), expected: "file.gif"),
    ])
    func untrustedNameBecomesSafeLeafName(_ testCase: Case) {
        // Arrange
        let untrusted = testCase.untrusted

        // Act
        let name = SafeFileName(untrusted: untrusted, sniffedExtension: testCase.sniffed)

        // Assert
        #expect(name.value == testCase.expected)
    }

    /// A name above 200 bytes is cut on a grapheme boundary to at most 200 bytes and keeps its extension, even
    /// when the stem is made of multi-byte emoji with modifiers.
    @Test func longNameIsCutOnGraphemeBoundaryKeepingExtension() {
        // Arrange
        let stem = String(repeating: "👍🏽", count: 40)
        let untrusted = stem + ".jpeg"

        // Act
        let name = SafeFileName(untrusted: untrusted, sniffedExtension: .known("jpeg"))

        // Assert
        #expect(name.value.utf8.count <= SafeFileName.maximumBytes)
        #expect(name.value.hasSuffix(".jpeg"))
        #expect(name.value.dropLast(5).allSatisfy { $0 == "👍🏽" })
        #expect(name.value.dropLast(5).count == (SafeFileName.maximumBytes - 5) / "👍🏽".utf8.count)
    }

    /// A stem whose first grapheme cluster alone is above the byte budget keeps nothing, so the name becomes
    /// `file` before the untrusted extension rather than a hidden name made of the extension alone.
    @Test func oversizedFirstGraphemeBeforeExtensionBecomesFileWithExtension() {
        // Arrange
        let untrusted = "a" + String(repeating: "\u{0301}", count: 120) + ".png"

        // Act
        let name = SafeFileName(untrusted: untrusted, sniffedExtension: .unknown)

        // Assert
        #expect(name.value == "file.png")
    }
}
