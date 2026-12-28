import AppKit
import FabricRichText
import Testing
@testable import FabricUI

@MainActor
struct ComposerDraftLineTests {
    @Test(arguments: ["> ", "- ", "1. ", "```", ""])
    func unfinishedLineSurvivesReopeningTheDraft(_ marker: String) throws {
        let fixture = ComposerControllerFixture()
        let surface = ComposerSurfaceTests.surface(fixture)
        let view = fixture.controller.textView
        fixture.type("\nIntro\n" + marker + "first\n")
        ComposerSurfaceTests.lay(surface)
        let position = try #require(view.draftEditingPosition)
        let (html, decoded) = DraftEditingPosition.unpack(position.header + "<p>draft</p>")
        #expect(html == "<p>draft</p>")
        #expect(decoded == position)
        let restored = ComposerControllerFixture()
        let reopened = restored.controller.textView
        reopened.setDocument(view.document)
        reopened.restoreEditingPosition(try #require(decoded))
        #expect(reopened.string == view.string)
        #expect(reopened.selectedRange() == view.selectedRange())
        fixture.type("second")
        restored.type("second")
        #expect(reopened.document == view.document)
    }

    @Test func oldDraftPositionsStillRestoreAndExcessivePaddingIsIgnored() throws {
        let prefix = "<!--fabric-draft-position 3 0 0 0.0"
        let old = try #require(DraftEditingPosition.unpack(prefix + "-->old").1)
        #expect(old.selection == NSRange(location: 3, length: 0))
        #expect(DraftEditingPosition.unpack(prefix + " 0 99999999 quote 0 0-->text").1 == old)
    }

    @Test func aTypedAddressAndAPastedChipKeepTheSameSelectionAfterRestore() throws {
        let writer = ComposerControllerFixture()
        let view = writer.controller.textView
        let url = try LinkURL("https://example.org/guide")
        writer.type("\n🚚 Use \(url.rawValue) today. Backup: ")
        view.insert(RichDocument(blocks: [.paragraph([.link(url, [.text(url.rawValue)])])]))
        writer.type(" tomorrow.")
        view.setSelectedRange((view.string as NSString).range(of: "today"))
        let position = try #require(DraftEditingPosition.including(["guide.pdf"], in: view.draftCopyPosition))
        let (html, saved) = DraftEditingPosition.unpack(position.header + HTMLSerializer.draft(view.document))
        #expect(saved == position)
        let reader = ComposerControllerFixture()
        let restored = reader.controller.textView
        restored.setDocument(RichContent.draft(html: html), position: saved)
        #expect(restored.string == view.string)
        #expect(restored.selectedRange() == view.selectedRange())
        reader.type("tonight")
        #expect(restored.string == "\n🚚 Use \(url.rawValue) tonight. Backup: \u{FFFC} tomorrow.")
        #expect(ComposerAddLinkTests.html(of: restored).components(separatedBy: "<a href=").count == 3)
    }
}
