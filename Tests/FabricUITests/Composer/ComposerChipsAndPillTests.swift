import AppKit
import FabricComponents
import FabricCore
import FabricPresentation
import FabricStrings
import FabricUI
import Testing

/// Slack's attachment chips and upload toast in the message box (DESIGN.md 3.11.8, `composer/009`, `020`): a file's
/// coloured file-type tile with a white glyph and its type under its name; the upload pill centred above the box, which
/// keeps its height while files upload.
@MainActor
struct ComposerChipsAndPillTests {
    /// The chip of a file at `path`, 2.4 MB, laid out at its size.
    static func chip(_ path: String) -> ComposerChipView {
        let url = URL(fileURLWithPath: path)
        let content = ComposerChipContent(attachment: .file(url), size: { _ in 2_400_000 })
        let chip = ComposerChipView(content: content, attachment: .file(url), image: nil)
        chip.frame = CGRect(origin: .zero, size: content.size)
        chip.layoutSubtreeIfNeeded()
        return chip
    }

    /// A PDF's chip has Slack's red 36 pt tile 13 pt in, a blue one for any other file, and the type Slack writes under the
    /// name ("PDF", "Zip", "Plain Text", "File") in 13 pt, the name in 15 pt bold; VoiceOver hears the name, the type and
    /// the size.
    @Test func fileChipsShowSlacksColouredTileAndTypeLine() {
        // Arrange
        let paths = ["/Volumes/Design/spec-review.pdf", "/Volumes/Design/w7-exactly-1gib.bin", "/Volumes/Design/captures.zip", "/Volumes/Design/notes.txt"]

        // Act
        let chips = paths.map(Self.chip)

        // Assert
        #expect(chips.map(\.content.detail) == [L10n.composerFileKindPdf(), L10n.composerFileKindFile(), L10n.composerFileKindZip(), L10n.composerFileKindText()])
        #expect(chips.map(\.content.kind.tile) == [.fileTilePDF, .fileTileGeneric, .fileTileGeneric, .fileTileGeneric])
        #expect(chips.allSatisfy { $0.tile.frame == CGRect(x: 13, y: 12, width: 36, height: 36) && $0.tile.plateRadius == 6 })
        #expect(chips[0].name.font?.pointSize == 15 && chips[0].name.font?.fontDescriptor.symbolicTraits.contains(.bold) == true)
        #expect(chips[0].detail.font?.pointSize == 13)
        #expect(chips[0].accessibilityLabel() == "spec-review.pdf, PDF, 2.4 MB")
        #expect(FabricColor.resolved(.fileTilePDF, in: .light).hex == 0xE12861 && FabricColor.resolved(.fileTileGeneric, in: .light).hex == 0x4A99CC)
    }

    /// A known ceiling refuses the same draft through Send and Return while the chip explains the refusal; the chip names
    /// the server's limit in the server's own units (ledger V2N-10: a 24 MiB limit read "25.2 MB").
    @Test func oversizedAttachmentDisablesSendAndKeepsTheDraft() throws {
        // Arrange
        let fixture = ComposerControllerFixture()
        let surface = ComposerSurfaceTests.surface(fixture)
        surface.attachmentLimit = { 25_165_824 }
        surface.attachmentLimitReason = { _ in "File is larger than the server accepts." }
        surface.fileSize = { _ in 26_214_400 }
        let attachment = ComposerAttachment.file(URL(fileURLWithPath: "/notes.txt"))

        // Act
        fixture.controller.attach([attachment])
        ComposerSurfaceTests.lay(surface)
        let chip = try #require(surface.chips.first)
        let send = surface.sendButton.isTinted
        let enabled = surface.sendButton.isEnabled
        let limit = chip.detail.stringValue
        let hasVisibleLimit = !chip.detail.isHiddenOrHasHiddenAncestor
        let issue = surface.noticeRow.sentence.stringValue
        fixture.controller.send()
        let refusedCount = surface.sendability.tooLargeChips
        let retainedAttachments = fixture.controller.attachments
        fixture.controller.removeAttachment(at: 0)
        ComposerSurfaceTests.lay(surface)

        // Assert
        #expect(!send && !enabled && refusedCount == 1)
        #expect(limit == "24 MB")
        #expect(hasVisibleLimit)
        #expect(issue.contains("notes.txt") && chip.accessibilityHelp()?.contains("larger") == true)
        #expect(retainedAttachments == [attachment])
        #expect(fixture.sender.sent.isEmpty && fixture.host.sentAttachments.isEmpty)
        #expect(surface.sendButton.isEnabled && surface.noticeRow.sentence.stringValue.isEmpty)
    }

    /// While the card's own uploads run, Slack's blue pill floats over the list, centred above the box with its bottom
    /// 14 pt above the box's top edge, reading "Uploading launch-plan.pdf" and "40%" in white; the box keeps the height it
    /// had, with no band of its own for the upload, and the pill goes when the uploads end.
    @Test func uploadPillFloatsAboveTheBoxWhichKeepsItsHeight() {
        // Arrange
        let fixture = ComposerControllerFixture()
        let host = ComposerFlippedView(frame: CGRect(x: 0, y: 0, width: 900, height: 600))
        let surface = ComposerSurfaceView(formatting: ComposerFormattingPreference())
        surface.frame = CGRect(x: 0, y: 450, width: 900, height: 100)
        host.addSubview(surface)
        surface.overlayHost = host
        surface.bind(fixture.controller)
        ComposerSurfaceTests.lay(surface)
        let resting = surface.glassContainer.frame

        // Act
        surface.uploads = ComposerUploads(label: L10n.composerUploadingOne(name: "launch-plan.pdf"), fraction: 0.4)
        ComposerSurfaceTests.lay(surface)
        let glass = surface.convert(surface.glassContainer.frame, to: host)
        let pill = surface.uploadPill
        let uploading = (shown: !pill.isHidden, frame: pill.frame, rows: surface.fillRows, box: surface.glassContainer.frame)
        surface.uploads = nil
        ComposerSurfaceTests.lay(surface)

        // Assert
        #expect(host.subviews.contains { $0 === pill })
        #expect(uploading.shown && uploading.rows == [.formatting] && uploading.box == resting)
        #expect(uploading.frame.height == 28 && abs(uploading.frame.maxY - (glass.minY - 14)) < 0.5, "\(uploading.frame) over \(glass)")
        #expect(abs(uploading.frame.midX - glass.midX) <= 1, "\(uploading.frame) over \(glass)")
        #expect(pill.label.stringValue == L10n.composerUploadingOne(name: "launch-plan.pdf") && pill.percentage.stringValue == "40%")
        #expect(pill.colours().fill == FabricColor.color(.uploadPill) && pill.plateRadius == 14)
        #expect(FabricColor.resolved(.uploadPill, in: .light).hex == 0x2E639E)
        #expect(pill.isHidden)
    }

    /// The edit's Cancel is Slack's small outlined button: its 1 pt outline is Slack's lighter grey (`composer/047`:
    /// #C5C4C3 to #CAC9C7, the role renders #C9C9C9 on white), not the message box's focused edge (#B6B6B7); Save Changes
    /// has none.
    @Test func cancelIsOutlinedInSlacksLighterGrey() {
        // Arrange
        let cancel = InlineEditorButton(title: L10n.composerEditCancel(), style: .outlined)
        let save = InlineEditorButton(title: L10n.composerEditSave(), style: .primary)

        // Act
        let outline = cancel.outline.map { FabricColor.resolved($0, in: .light).over(SRGBValue(red: 1, green: 1, blue: 1)).hex }

        // Assert
        #expect(cancel.outline == .composerEditButtonEdge && save.outline == nil)
        #expect(outline == 0xC9C9C9, "\(String(describing: outline.map { String($0, radix: 16) }))")
    }
}
