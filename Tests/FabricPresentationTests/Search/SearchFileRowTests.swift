import FabricCore
import Testing

@testable import FabricPresentation

/// A file result as Slack's results draw it: the file as a card under its message's text, which is the caption alone.
@Suite
@MainActor
struct SearchFileRowTests {
    /// A picture, a video and a document each become a text row and a card naming the file, a picture and a video as a
    /// visual file; the card's name is the file's name, else the message's body. Mistake: a picture drawn inline, a
    /// video named as a document, or a card with no name.
    @Test func aFileBecomesARowAndACardNamingIt() throws {
        // Arrange
        let picture = try MediaViewerModelTests.row("$p", .image, filename: "swatches.png")
        let video = try MediaViewerModelTests.row("$v", .video, body: "clip.mov")
        let document = try MediaViewerModelTests.row("$d", .file, filename: "palette.pdf")

        // Act
        let rows = [picture, video, document].map { $0.searchFileRow }

        // Assert
        #expect(rows.map { $0?.file.name } == ["swatches.png", "clip.mov", "palette.pdf"])
        #expect(rows.map { $0?.file.kind } == [.visual, .visual, .document])
        #expect(rows.allSatisfy { $0?.captioned == false })
        #expect(rows.allSatisfy { if case .message = $0?.row.content { true } else { false } })
        #expect(rows.map { $0?.row.id } == [picture.id, video.id, document.id])
    }

    /// A sticker and a message that is no file draw as they do in the conversation. Mistake: a sticker shown as a file
    /// card.
    @Test func aStickerAndATextRowAreNoFiles() throws {
        // Arrange
        let sticker = try MediaViewerModelTests.row("$s", .sticker)
        let removed = try MediaViewerModelTests.text("$t")

        // Act
        let rows = [sticker, removed].map { $0.searchFileRow }

        // Assert
        #expect(rows.allSatisfy { $0 == nil })
    }
}
