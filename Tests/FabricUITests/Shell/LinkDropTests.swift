import AppKit
import FabricPresentation
import FabricTestViews
import FabricUI
import Foundation
import Testing

/// A link dropped on the main window (the owner's request of 2026-11-17): the window's root view takes a drag no view
/// inside takes and offers Copy only for a URL or text that reads as a link to a message, a conversation or a person,
/// and the drop opens it; anything else, a text longer than any link, or a drag over a sheet or an in-window modal is not
/// taken and opens nothing. Every drag is played on a pasteboard of its own (`ScriptedDrag`), never the general one.
/// Made-up IDs on example.org.
@MainActor
struct LinkDropTests {
    /// A link to the message `$launch` of `!plans:example.org`.
    static let message = "https://matrix.to/#/!plans:example.org/$launch?via=example.org"

    /// The window's root view with a link drop that records what it opens, refusing while `refuses` says so.
    static func field(refuses: @escaping @MainActor () -> Bool = { false }, opened: @escaping @MainActor (PastedLink) -> Void) -> FieldView {
        let field = FieldView(state: FieldState(options: .fixed(.standard)), frame: CGRect(x: 0, y: 0, width: 800, height: 600))
        field.linkDrop = LinkDrop(refuses: refuses, opens: opened)
        return field
    }

    /// Drags `drag` over `field` and drops it: the operation shown, whether the drop was taken.
    static func drop(_ drag: ScriptedDrag, on field: FieldView) -> (shown: NSDragOperation, taken: Bool) {
        let shown = field.draggingEntered(drag)
        let taken = field.prepareForDragOperation(drag) && field.performDragOperation(drag)
        drag.release()
        return (shown, taken)
    }

    /// A drag carrying `text` as a URL alone, as a link dragged out of a browser carries it.
    static func urlDrag(_ text: String) -> ScriptedDrag {
        let drag = ScriptedDrag()
        drag.draggingPasteboard.declareTypes([.URL], owner: nil)
        drag.draggingPasteboard.setString(text, forType: .URL)
        return drag
    }

    /// A link dragged as text or as a URL shows Copy and opens once when dropped; the root view is registered for both
    /// types. Fails if the field takes no drags, shows no Copy, or opens anything else or nothing.
    @Test func aDroppedLinkOpensWhetherItCameAsTextOrAsAURL() throws {
        // Arrange
        var opened: [PastedLink] = []
        let field = Self.field { opened.append($0) }
        let link = try #require(PastedLink(Self.message))

        // Act
        let asText = Self.drop(ScriptedDrag(text: Self.message), on: field)
        let asURL = Self.drop(Self.urlDrag("https://matrix.to/#/@alice:example.org"), on: field)

        // Assert
        #expect(Set(field.registeredDraggedTypes) == Set(LinkDrop.draggedTypes))
        #expect(asText.shown == .copy && asText.taken)
        #expect(asURL.shown == .copy && asURL.taken)
        #expect(opened == [link, try #require(PastedLink("https://matrix.to/#/@alice:example.org"))])
    }

    /// Text that is no link, a web address, a megabyte that begins as a link, and a file's URL are not taken: no Copy,
    /// no drop, nothing opened. Fails if any of them is offered Copy or opens something.
    @Test func anythingButALinkIsNotTaken() {
        // Arrange
        var opened: [PastedLink] = []
        let field = Self.field { opened.append($0) }
        let drags = [
            ScriptedDrag(text: "hello"), ScriptedDrag(text: "https://example.org/page"),
            ScriptedDrag(text: Self.message + "&pad=" + String(repeating: "a", count: 1 << 20)),
            ScriptedDrag(files: [URL(filePath: "/Users/example/plans.txt")]),
        ]

        // Act
        let results = drags.map { Self.drop($0, on: field) }

        // Assert
        #expect(results.allSatisfy { $0.shown.isEmpty && !$0.taken })
        #expect(opened.isEmpty)
    }

    /// While a sheet is up on the window, or an in-window modal (Delete Message's dim layer) shows over the field, a
    /// dragged link is not taken; a field with no link drop takes no drags at all. Fails if a link opens behind a
    /// sheet or a modal, or if a field without a drop registers for drags.
    @Test func noLinkIsTakenUnderASheetOrAModal() {
        // Arrange
        var opened: [PastedLink] = []
        let sheet = SheetState()
        let field = Self.field(refuses: { sheet.isUp }) { opened.append($0) }
        let bare = FieldView(state: FieldState(options: .fixed(.standard)), frame: CGRect(x: 0, y: 0, width: 800, height: 600))

        // Act
        let underSheet = Self.drop(ScriptedDrag(text: Self.message), on: field)
        sheet.isUp = false
        field.addSubview(ModalScrimView())
        let underModal = Self.drop(ScriptedDrag(text: Self.message), on: field)
        let onBare = Self.drop(ScriptedDrag(text: Self.message), on: bare)

        // Assert
        #expect(underSheet.shown.isEmpty && !underSheet.taken)
        #expect(underModal.shown.isEmpty && !underModal.taken)
        #expect(onBare.shown.isEmpty && !onBare.taken)
        #expect(bare.registeredDraggedTypes.isEmpty)
        #expect(opened.isEmpty)
    }
}

/// Whether a sheet is up, as the window's controller answers it.
@MainActor
private final class SheetState {
    /// Up at first.
    var isUp = true
}
