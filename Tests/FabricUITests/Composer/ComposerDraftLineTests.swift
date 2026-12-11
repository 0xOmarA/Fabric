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
}
