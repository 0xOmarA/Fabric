import AppKit
import FabricCore
import FabricStrings
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// C68 address and person prompts hold invalid input in the same field until the user corrects it.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct RoomAdminPromptRenders {
    /// Return refuses invalid values and the same field accepts the correction.
    /// The field's frame keeps room for its focus halo; the drawn box is its alignment rectangle.
    @Test(arguments: [false, true]) func invalidRoomAdminInputStaysInItsPrompt(person: Bool) throws {
        // Arrange
        let question = PromptQuestion(
            title: person ? L10n.roomAdminAddRoleQuestion() : L10n.roomAdminPublishedAddress(),
            detail: person ? L10n.roomAdminAddRoleDetail() : L10n.roomAdminAddressDetail(),
            confirm: FormsCopy.saveChanges, cancel: FormsCopy.cancel)
        let field = FormTextBox(placeholder: person ? L10n.roomAdminPersonPlaceholder() : L10n.roomAdminAddressPlaceholder())
        let refusal = person ? L10n.roomAdminNotAPerson() : L10n.roomAdminNotAnAddress()
        let invalid = "unparseable"
        let valid = person ? "@alex:example.org" : "#lobby:example.org"
        let sheet = PromptSheet(question: question, field: field) { value in
            let allowed = person ? (try? UserId(value)) != nil : (try? RoomAlias(value)) != nil
            return allowed ? nil : refusal
        }
        let window = sheet.window
        let picker = try #require(sheet.sheet)
        let confirm = try #require(sheet.confirmButton)
        let error = try #require(sheet.errorLabel)
        var responses: [NSApplication.ModalResponse] = []
        sheet.onEnd = { responses.append($0) }
        field.onReturn = { confirm.performClick(nil) }
        let folder = try DesignRenders.folder(named: "room-admin")
        let state = person ? "person" : "address"
        let before = confirm.isEnabled

        // Act
        field.text = invalid
        field.onChange?(field.text)
        field.onReturn?()
        let invalidEnabled = confirm.isEnabled
        let afterReturn = responses
        let invalidRenders = try Self.render(window, to: folder, state: "\(state)-invalid")
        let textBeforeCorrection = field.text
        let order = picker.body.arrangedSubviews
        field.text = valid
        field.onChange?(field.text)
        let validRenders = try Self.render(window, to: folder, state: "\(state)-valid")
        field.onReturn?()

        // Assert
        #expect(!before && !invalidEnabled && afterReturn.isEmpty)
        #expect(textBeforeCorrection == invalid && field.text == valid)
        let box = field.alignmentRect(forFrame: NSRect(origin: .zero, size: field.fittingSize))
        #expect(order.last.map { error.isDescendant(of: $0) } == true && box.height == 45.5, "\(box)")
        #expect(error.isHidden && confirm.isEnabled && responses == [.alertFirstButtonReturn])
        #expect(invalidRenders.count == 4 && validRenders.count == 4)
        for render in invalidRenders {
            let words = RenderedText.texts(in: render.sidecar)
            #expect(words.joined(separator: " ").contains(refusal))
        }
        for render in validRenders {
            let words = RenderedText.texts(in: render.sidecar)
            #expect(!words.joined(separator: " ").contains(refusal))
        }
    }

    /// Draws the same AppKit sheet in light and dark at both contrast levels.
    private static func render(_ window: NSWindow, to folder: RenderRunFolder, state: String) throws -> [RenderOutput] {
        try [RenderSet.a, .c].flatMap { set in
            try set.appearances.map { appearance in
                let key = try RenderKey(surface: "c-room-admin-prompts", state: state, appearance: appearance, contrast: set.contrast)
                return try WindowRenderer.render(window, RenderRequest(key: key), into: folder)
            }
        }
    }
}
