import AppKit
import FabricCore
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// Add Role uses the real people controls to select one offered person and keep their address with the portrait.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct RoomRoleMemberPickerRenders {
    /// A stale response cannot select a look-alike or advance from a typed ID outside the roster.
    @Test func namedSelectionUsesTheCurrentEligibleRoster() throws {
        // Arrange
        let picker = RoomRoleMemberPicker()
        let sheet = PromptSheet(
            question: PromptQuestion(title: "Add Role", detail: "", confirm: "Next", cancel: FormsCopy.cancel),
            control: picker.view, focus: picker.field.tokens.input)
        let window = sheet.window
        let original = PersonSuggestion(user: try UserId("@first:example.org"), name: "Sam", showsUserID: true)
        let wanted = PersonSuggestion(user: try UserId("@second:example.net"), name: "Sam", showsUserID: true)
        let lookAlike = PersonSuggestion(user: try UserId("@first:elsewhere.example"), name: "Sam", showsUserID: true)
        var reads: [Int] = []
        picker.search = { _, revision in reads.append(revision) }
        let folder = try DesignRenders.folder(named: "room-admin")

        // Act
        picker.open()
        let first = try #require(reads.first)
        picker.field.tokens.onTextChange?("Sam")
        let latest = try #require(reads.last)
        picker.show([lookAlike], revision: first)
        let staleSelected = picker.field.tokens.onChoose?()
        picker.show([original, wanted], revision: latest)
        let choices = try Self.render(window, in: folder, state: "matching-members")
        _ = picker.field.tokens.onMoveHighlight?(1)
        let chosen = picker.field.tokens.onChoose?()
        let selected = try Self.render(window, in: folder, state: "selected-member")
        let name = picker.field.tokens.tokens.first?.name
        let member = picker.member
        picker.field.tokens.onTextChange?("@not-in-room:example.org")
        picker.show([], revision: try #require(reads.last))
        let empty = try Self.render(window, in: folder, state: "no-eligible-member")

        // Assert
        #expect(first != latest && staleSelected == false && chosen == true)
        #expect(name == wanted.name && member == wanted && picker.member == nil)
        #expect(choices.count == 4 && selected.count == 4 && empty.count == 4)
        #expect(choices.allSatisfy { $0.contains(original.user.rawValue) && $0.contains(wanted.user.rawValue) })
        #expect(selected.allSatisfy { $0.contains(wanted.user.rawValue) && !$0.contains(original.user.rawValue) })
        #expect(empty.allSatisfy { $0.contains(FormsCopy.noEligibleRoleMember) })
    }

    /// Reads the fitted prompt in each appearance at both contrasts.
    private static func render(_ window: NSWindow, in folder: RenderRunFolder, state: String) throws -> [String] {
        try [RenderSet.a, .c].flatMap { set in
            try set.appearances.map { appearance in
                let key = try RenderKey(surface: "c-role-picker", state: state, appearance: appearance, contrast: set.contrast)
                let output = try WindowRenderer.render(window, RenderRequest(key: key), into: folder)
                return RenderedText.texts(in: output.sidecar).joined(separator: " ")
            }
        }
    }
}
