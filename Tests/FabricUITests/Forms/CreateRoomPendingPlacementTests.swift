import AppKit
import FabricCore
import FabricPresentation
import FabricTestTime
import Testing

@testable import FabricUI

/// Creation keeps the submitted recipient names visible without an editable field during both waits.
@MainActor
struct CreateRoomPendingPlacementTests {
    /// The submitted snapshot stays visible, with a spinner in Create and no text editing or second submit.
    @Test(arguments: [NSAppearance.Name.aqua, .darkAqua, .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua])
    func creatingAndTimedOutKeepTheSameSubmittedPeople(appearance: NSAppearance.Name) async throws {
        // Arrange
        let time = ManualTimeSource()
        let hold = Gate()
        let room = try RoomId("!created:example.org")
        var script = ScriptedRoomGateways.Script()
        script.create = { _ in
            await hold.wait()
            return .created(room)
        }
        let gateway = ScriptedRoomGateways(script)
        let model = CreateRoomModel(creator: gateway, offer: .plainRoomsOnly, time: time.timeSource)
        let controller = CreateRoomSheetController(model: model, context: NewRoomContext(server: "example.org"))
        let window = DirectoryPointerTests.window(for: controller)
        window.appearance = NSAppearance(named: appearance)
        defer {
            hold.open()
            window.close()
        }
        var draft = NewRoomDraft()
        draft.name = "Plans"
        draft.people = [
            PersonToken(user: try UserId("@noor:example.org"), name: "Noor"),
            PersonToken(user: try UserId("@leila:example.org"), name: "Leila"),
        ]
        controller.prefill(draft, step: 3)
        let editable = try #require(DirectoryPointerTests.views(of: PeopleTokenField.self, in: controller.view).first)

        // Act
        controller.createPressed()
        await model.awaitHeld(at: hold)
        DirectoryPointerTests.apply(controller, in: window)
        let pending = try #require(controller.sheet?.buttons.last)
        let spinner = try #require(DirectoryPointerTests.views(of: SlackSpinnerView.self, in: pending).first)
        let pendingWords = DirectoryPointerTests.views(of: NSTextField.self, in: controller.view).map(\.stringValue)
        let fields = DirectoryPointerTests.views(of: PeopleTokenField.self, in: controller.view)
        let stillEditing = editable.input.currentEditor() != nil
        if let index = editable.tokens.indices.first {
            editable.remove(at: index)
        }
        controller.showStep(2)
        controller.createPressed()
        await time.settle()
        await time.advance(by: CreateRoomModel.limit)
        DirectoryPointerTests.apply(controller, in: window)
        let timeoutWords = DirectoryPointerTests.views(of: NSTextField.self, in: controller.view).map(\.stringValue)
        hold.open()
        await model.settled()

        // Assert
        let waiting = try #require(timeoutWords.firstIndex(of: FormsCopy.creationStillOnItsWay))
        let firstName = try #require(timeoutWords.firstIndex(of: "Noor"))
        #expect(waiting < firstName && timeoutWords.contains("Leila"))
        #expect(pendingWords.contains("Noor") && pendingWords.contains("Leila"))
        #expect(fields.isEmpty && !stillEditing && !pending.isEnabled)
        #expect(pending.frame.height == 36 && spinner.frame.size == CGSize(width: 14, height: 14))
        #expect(controller.stepShown == 3 && controller.draft.people == draft.people)
        #expect(controller.sheet?.buttons.allSatisfy { !$0.isEnabled } == true)
        #expect(gateway.asked.filter { $0.hasPrefix("create") }.count == 1)
    }
}
