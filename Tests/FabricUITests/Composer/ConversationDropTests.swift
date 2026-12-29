import AppKit
import FabricAccount
import FabricCore
import FabricStrings
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestViews
import FabricUI
import Foundation
import Testing
@testable import FabricPresentation

/// Files dropped on a conversation (Slack's drag to upload): a drop on the transcript or on the message box becomes the
/// message box's chips as Add › Files… makes them, under Slack's drop highlight; a conversation where the account can't
/// send refuses the drop and says so; a guest gets Add › Files…'s explanation; a drag of text stays the box's own.
@MainActor
@Suite(.scratchDirectory)
struct ConversationDropTests {
    /// A card 900 by 700 holding a surface that shows `fixture`'s composer for the open room "design-review".
    static func card(_ fixture: ComposerControllerFixture) -> (card: ConversationDropView, surface: ComposerSurfaceView) {
        let card = ConversationDropView(frame: CGRect(x: 0, y: 0, width: 900, height: 700))
        let surface = ComposerSurfaceTests.surface(fixture)
        surface.show(subject: ComposerSubject(name: "design-review", glyph: .number, notEncrypted: false))
        card.addSubview(surface)
        surface.overlayHost = card
        card.dropSurface = surface
        return (card, surface)
    }

    /// A text file in the test's scratch folder.
    static func file(_ name: String) throws -> URL {
        let url = try TestScratch.newFolder(named: "drops").appending(path: name, directoryHint: .notDirectory)
        try Data("notes\n".utf8).write(to: url)
        return url
    }

    @Test func namesakeRoomsStayDistinctWhileWritingAndDroppingFiles() throws {
        let aliases = RoomListItem.addressLabels([
            "music": "#studio-auditorium-guest-communications-evening-music:example.org",
            "drama": "#studio-auditorium-guest-communications-evening-drama:example.org",
        ], own: try UserId("@sam:example.org"))
        let fixture = ComposerControllerFixture()
        let (card, surface) = Self.card(fixture)
        let drag = ScriptedDrag(files: [try Self.file("Rehearsal.png")])
        defer { drag.release() }
        for (room, alias) in aliases {
            let title = ConversationHeaderContent(
                name: "Evening team and guest communications", kind: .privateRoom, star: .absent, notEncrypted: true,
                members: nil, alerts: .absent, tabs: .messagesOnly, addressLabel: alias)
            surface.show(subject: ComposerSubject(header: title))
            for width in [400, 670, 940] {
                surface.frame.size.width = CGFloat(width)
                ComposerSurfaceTests.lay(surface)
                #expect(surface.placeholder.name?.contains(room) == true)
                #expect(surface.placeholder.suffix != nil)
                #expect(fixture.controller.textView.accessibilityLabel()?.contains(alias.full) == true)
            }
            #expect(card.draggingEntered(drag) == .copy)
            card.dropHighlight.layoutSubtreeIfNeeded()
            let label = card.dropHighlight.titleField
            #expect(label.stringValue.contains(room))
            #expect(label.stringValue.contains("Evening team"))
            #expect(label.sizeThatFits(CGSize(width: label.frame.width, height: .greatestFiniteMagnitude)).height <= label.frame.height)
            #expect(!label.frame.intersects(card.dropHighlight.detailField.frame))
            #expect(card.dropHighlight.accessibilityLabel()?.contains(alias.full) == true)
            card.draggingExited(drag)
        }
    }

    /// Files dragged over the conversation show Slack's highlight naming the room, a drop makes them chips in order, as
    /// Add › Files… would, and the highlight goes.
    @Test func filesDroppedOnTheConversationBecomeChips() throws {
        let fixture = ComposerControllerFixture()
        let (card, _) = Self.card(fixture)
        let files = [try Self.file("a.txt"), try Self.file("b.txt")]
        let drag = ScriptedDrag(files: files)
        defer { drag.release() }

        let operation = card.draggingEntered(drag)
        let highlighted = card.dropHighlight.isHidden ? nil : card.dropHighlight.content
        let onTop = card.subviews.last === card.dropHighlight
        let prepared = card.prepareForDragOperation(drag)
        let dropped = card.performDragOperation(drag)

        #expect(operation == .copy)
        #expect(highlighted?.title == L10n.composerDropTitle(name: UserText("#design-review")))
        #expect(highlighted?.detail == L10n.composerDropDetail())
        #expect(onTop)
        #expect(prepared && dropped)
        #expect(fixture.controller.attachments == files.map(ComposerAttachment.file))
        #expect(card.dropHighlight.isHidden)
    }

    /// A drop on the message box itself goes to the card: chips, never the file's path typed into the text.
    @Test func filesDroppedOnTheMessageBoxBecomeChipsNotText() throws {
        let fixture = ComposerControllerFixture()
        let (card, _) = Self.card(fixture)
        let file = try Self.file("notes.txt")
        let drag = ScriptedDrag(files: [file])
        defer { drag.release() }
        let box = fixture.controller.textView

        let operation = box.draggingEntered(drag)
        let highlighted = !card.dropHighlight.isHidden
        let dropped = box.performDragOperation(drag)

        #expect(operation == .copy)
        #expect(highlighted)
        #expect(dropped)
        #expect(fixture.controller.attachments == [.file(file)])
        #expect(box.string.isEmpty)
    }

    /// An image dragged out of another application, PNG data alone, becomes one image chip.
    @Test func imageDataDroppedBecomesAnImageChip() {
        let fixture = ComposerControllerFixture()
        let (card, _) = Self.card(fixture)
        let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        let drag = ScriptedDrag(image: png, type: .png)
        defer { drag.release() }

        _ = card.draggingEntered(drag)
        let dropped = card.performDragOperation(drag)

        #expect(dropped)
        #expect(fixture.controller.attachments == [.image(png, typeIdentifier: NSPasteboard.PasteboardType.png.rawValue)])
    }

    /// Where a bar replaces the composer (an invite, a left room), the drag shows the refusal, the pointer offers no
    /// copy, and a drop adds nothing.
    @Test func conversationWhereTheAccountCannotSendRefusesTheDrop() throws {
        let fixture = ComposerControllerFixture()
        let (card, surface) = Self.card(fixture)
        surface.showReplacement(FixedBar(height: 44))
        let drag = ScriptedDrag(files: [try Self.file("a.txt")])
        defer { drag.release() }

        let operation = card.draggingEntered(drag)
        let highlighted = card.dropHighlight.isHidden ? nil : card.dropHighlight.content
        let dropped = card.performDragOperation(drag)

        #expect(operation == [])
        #expect(highlighted == .refused(title: L10n.composerDropRefusedTitle(), detail: L10n.composerDropRefusedDetail()))
        #expect(!dropped)
        #expect(fixture.controller.attachments.isEmpty)
        #expect(fixture.host.requests.isEmpty)
    }

    /// A guest's drop is refused with Add › Files…'s own explanation: the highlight says it, and the drop asks the host
    /// for the "needs a full account" sheet.
    @Test func guestDropShowsTheFullAccountExplanation() throws {
        let fixture = ComposerControllerFixture(capabilities: LiveCapabilities(AccountCapabilities(access: .guest, versions: .unknown(.notYetLoaded))))
        let (card, _) = Self.card(fixture)
        let drag = ScriptedDrag(files: [try Self.file("a.txt")])
        defer { drag.release() }

        _ = card.draggingEntered(drag)
        let highlighted = card.dropHighlight.content
        let dropped = card.performDragOperation(drag)

        #expect(highlighted == .refused(title: L10n.composerDropRefusedTitle(), detail: GuestCopy.needsFullAccount(.sendAttachment)))
        #expect(!dropped)
        #expect(fixture.controller.attachments.isEmpty)
        #expect(fixture.host.requests == ["needsFullAccount"])
    }

    /// A drag of text alone is not the card's: no highlight over the conversation, and the message box handles it as the
    /// text system does.
    @Test func textDragIsLeftToTheMessageBox() {
        let fixture = ComposerControllerFixture()
        let (card, _) = Self.card(fixture)
        let drag = ScriptedDrag(text: "hello")
        defer { drag.release() }

        let onCard = card.draggingEntered(drag)
        let shown = !card.dropHighlight.isHidden
        let taken = card.performDragOperation(drag)

        #expect(onCard == [])
        #expect(!shown)
        #expect(!taken)
        #expect(fixture.controller.attachments.isEmpty)
    }

    /// A folder dragged from Finder is not a file Files… could choose: nothing is taken.
    @Test func folderAloneIsNotTaken() throws {
        let fixture = ComposerControllerFixture()
        let (card, _) = Self.card(fixture)
        let folder = try TestScratch.newFolder(named: "folder")
        let drag = ScriptedDrag(files: [folder])
        defer { drag.release() }

        let operation = card.draggingEntered(drag)
        let taken = card.performDragOperation(drag)

        #expect(operation == [])
        #expect(!taken)
        #expect(fixture.controller.attachments.isEmpty)
    }

    /// The highlight names a person's conversation without "#", and reads as one static text to VoiceOver: the title as
    /// its label, the second line as its value.
    @Test func highlightNamesAPersonAndReadsAsOneText() throws {
        let fixture = ComposerControllerFixture()
        let (card, surface) = Self.card(fixture)
        surface.show(subject: ComposerSubject(name: "Ava Chen", glyph: nil, notEncrypted: false))
        let drag = ScriptedDrag(files: [try Self.file("a.txt")])
        defer { drag.release() }

        _ = card.draggingEntered(drag)
        let highlight = card.dropHighlight

        #expect(highlight.content.title == L10n.composerDropTitle(name: UserText("Ava Chen")))
        #expect(highlight.isAccessibilityElement())
        #expect(highlight.accessibilityRole() == .staticText)
        #expect(highlight.accessibilityLabel() == L10n.composerDropTitle(name: UserText("Ava Chen")))
        #expect(highlight.accessibilityValue() as? String == L10n.composerDropDetail())
        #expect(highlight.hitTest(CGPoint(x: 450, y: 350)) == nil)
    }
}
