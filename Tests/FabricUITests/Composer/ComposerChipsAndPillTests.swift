import AppKit
import FabricComponents
import FabricCore
import FabricPresentation
import FabricStrings
import FabricUI
import Testing

/// Attachment previews and progress during the next draft.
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
        let paths = ["/Volumes/Design/spec-review.pdf", "/Volumes/Design/w7-exactly-1gib.bin", "/Volumes/Design/captures.zip", "/Volumes/Design/notes.txt"]

        let chips = paths.map(Self.chip)

        #expect(chips.map(\.content.detail) == [L10n.composerFileKindPdf(), L10n.composerFileKindFile(), L10n.composerFileKindZip(), L10n.composerFileKindText()])
        #expect(chips.map(\.content.kind.tile) == [.fileTilePDF, .fileTileGeneric, .fileTileGeneric, .fileTileText])
        #expect(chips.allSatisfy { $0.tile.frame == CGRect(x: 13, y: 13, width: 36, height: 36) && $0.tile.plateRadius == 8 })
        #expect(chips[0].name.font?.pointSize == 15 && chips[0].name.font?.fontDescriptor.symbolicTraits.contains(.bold) == true)
        #expect(chips[0].detail.font?.pointSize == 13)
        #expect(chips[0].accessibilityLabel() == "spec-review.pdf, PDF, 2.4 MB")
        #expect(FabricColor.resolved(.fileTilePDF, in: .light).hex == 0xE01E5A && FabricColor.resolved(.fileTileGeneric, in: .light).hex == 0x4A99CC)
    }

    @Test func similarFilenamesKeepTheirMiddleWordsWhenBothFit() {
        let fixture = ComposerControllerFixture()
        let surface = ComposerSurfaceTests.surface(fixture)
        let names = ["Reception — revised schedule.txt", "Reception — preview schedule.txt"]
        fixture.controller.attach(names.map { .file(URL(fileURLWithPath: "/Schedules/" + $0)) })
        ComposerSurfaceTests.lay(surface)
        #expect(surface.chips.map { $0.name.stringValue } == names)
        for chip in surface.chips {
            #expect(chip.name.frame.width >= chip.name.fittingSize.width)
        }
    }

    /// A known ceiling refuses the same draft through Send and Return while the chip explains the refusal; the chip names
    /// the server's limit in the server's own units (ledger V2N-10: a 24 MiB limit read "25.2 MB").
    @Test func oversizedAttachmentDisablesSendAndKeepsTheDraft() throws {
        let fixture = ComposerControllerFixture()
        let surface = ComposerSurfaceTests.surface(fixture)
        surface.attachmentLimit = { 25_165_824 }
        surface.attachmentLimitReason = { _ in "File is larger than the server accepts." }
        surface.fileSize = { _ in 26_214_400 }
        let attachment = ComposerAttachment.file(URL(fileURLWithPath: "/notes.txt"))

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

        #expect(!send && !enabled && refusedCount == 1)
        #expect(limit == "24 MB")
        #expect(hasVisibleLimit)
        #expect(issue.contains("notes.txt") && chip.accessibilityHelp()?.contains("larger") == true)
        #expect(retainedAttachments == [attachment])
        #expect(fixture.sender.sent.isEmpty && fixture.host.sentAttachments.isEmpty)
        #expect(surface.sendButton.isEnabled && surface.noticeRow.sentence.stringValue.isEmpty)
    }

    /// Sending another file must not displace the next draft or compete with a typing notice.
    @Test func progressSharesTheTypingStripWithoutRemeasuringTheDraft() throws {
        let fixture = ComposerControllerFixture()
        let surface = ComposerSurfaceTests.surface(fixture, width: 560)
        fixture.controller.textView.insertText("The second print goes to reception.", replacementRange: NSRange(location: 0, length: 0))
        surface.showTyping(try TypingLineTests.members(1))
        ComposerSurfaceTests.lay(surface)
        let status = surface.uploadStatus
        let resting = surface.glassContainer.frame
        let height = surface.frame.height
        let stats = surface.statistics
        #expect(status.isHidden && !surface.returnHint.isHidden)

        let caption = L10n.composerUploadingOne(name: "launch-plan.pdf")
        for fraction in [0.01, 0.4, 1] {
            surface.uploads = ComposerUploads(label: caption, fraction: fraction)
            surface.layoutSubtreeIfNeeded()
            #expect(status.isDescendant(of: surface.strip) && !status.isHidden && surface.returnHint.isHidden)
            #expect(!surface.typingLine.isHidden && surface.typingLine.frame.maxX < status.frame.minX)
            #expect(status.accessibilityLabel() == caption)
            #expect(surface.glassContainer.frame == resting)
        }
        surface.uploads = nil
        surface.layoutSubtreeIfNeeded()

        #expect(status.isHidden && !surface.returnHint.isHidden)
        #expect(surface.statistics.hostLayouts == stats.hostLayouts && surface.statistics.textMeasures == stats.textMeasures)
        #expect(surface.accessoryHeight(cardHeight: 700) == height)
    }

    /// The edit's Cancel is Slack's small outlined button: its 1 pt outline is Slack's lighter grey (`composer/047`:
    /// #C5C4C3 to #CAC9C7, the role renders #C9C9C9 on white), not the message box's focused edge (#B6B6B7); Save Changes
    /// has none.
    @Test func cancelIsOutlinedInSlacksLighterGrey() {
        let cancel = InlineEditorButton(title: L10n.composerEditCancel(), style: .outlined)
        let save = InlineEditorButton(title: L10n.composerEditSave(), style: .primary)

        let outline = cancel.outline.map { FabricColor.resolved($0, in: .light).over(SRGBValue(red: 1, green: 1, blue: 1)).hex }

        #expect(cancel.outline == .composerEditButtonEdge && save.outline == nil)
        #expect(outline == 0xC9C9C9, "\(String(describing: outline.map { String($0, radix: 16) }))")
    }
}
