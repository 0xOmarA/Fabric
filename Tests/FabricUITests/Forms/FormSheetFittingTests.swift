import AppKit
import FabricCore
import FabricTestTime
import QuartzCore
import Testing

@testable import FabricUI

/// Geometry checks for a room form that changes size in place.
@MainActor
struct FormSheetFittingTests {
    /// The guest invite hint increases the window's height and the controller's preferred height. Choosing a
    /// local invitee gives the space back. A stale preferred size or a footer inset that moves fails the test.
    @Test(arguments: DesignAppearance.allCases)
    func addPeopleFitsTheGuestHintAndShrinksWhenItGoes(appearance: DesignAppearance) throws {
        // Arrange
        let gateways = ScriptedRoomGateways()
        let time = ManualTimeSource()
        let room = try RoomId("!plans:example.org")
        let guestServer = try ServerName("example.org")
        let local = PersonToken(user: try UserId("@river:example.org"), name: "River")
        let remote = PersonToken(user: try UserId("@river:other.example.org"), name: "River")
        let model = InviteModel(room: room, inviter: gateways, people: gateways, hints: .guestOf(guestServer), time: time.timeSource)
        let controller = InviteSheetController(model: model, title: nil) {}
        let window = SheetWindow(contentViewController: controller)
        window.styleMask = [.titled, .fullSizeContentView]
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.appearance = appearance.appearance
        window.isReleasedWhenClosed = false
        window.setContentSize(controller.preferredContentSize)
        defer { window.close() }
        let sheet = try #require(controller.sheet)
        sheet.contrast = appearance.isHighContrast ? .increased : .standard
        let action = try #require(sheet.buttons.last)

        // Act
        let startedDisabled = !action.isEnabled
        controller.prefill([local])
        let noHint = Self.layout(window, sheet: sheet, button: action)
        controller.prefill([remote])
        let withHint = Self.layout(window, sheet: sheet, button: action)
        let guestCanSubmit = action.isEnabled
        controller.prefill([local])
        let cleared = Self.layout(window, sheet: sheet, button: action)
        controller.prefill([])

        // Assert
        #expect(controller.sheet === sheet)
        #expect(startedDisabled && guestCanSubmit && !action.isEnabled)
        #expect(withHint.size.height >= noHint.size.height + 18)
        #expect(abs(cleared.size.height - noHint.size.height) < 0.5)
        for state in [noHint, withHint, cleared] {
            #expect(abs(state.size.width - 520) < 0.5)
            #expect(abs(state.preferred.height - state.size.height) < 0.5)
            #expect(abs(state.footerBottom - 24) < 0.5)
        }
    }

    /// New detail can wrap to multiple lines while the user is typing. A stale preferred height or replacing the
    /// field when the prompt's detail changes fails this test.
    @Test func promptRefitsItsDetailAndKeepsTheField() throws {
        // Arrange
        let detail = "Choose a conversation."
        let field = FormTextBox(placeholder: "Conversation")
        let controller = PromptSheet(
            question: PromptQuestion(title: "Move the message", detail: detail, confirm: "Move", cancel: "Cancel"),
            field: field)
        let window = controller.window
        defer { window.close() }
        let sheet = try #require(controller.sheet)
        let action = try #require(controller.confirmButton)

        // Act
        field.text = "Planning"
        let short = Self.layout(window, sheet: sheet, button: action)
        controller.showDetail(String(repeating: "Choose a conversation that allows messages. ", count: 4))
        let tall = Self.layout(window, sheet: sheet, button: action)
        controller.showDetail(detail)
        let restored = Self.layout(window, sheet: sheet, button: action)

        // Assert
        #expect(controller.sheet === sheet && controller.field === field)
        #expect(field.text == "Planning")
        #expect(tall.size.height >= short.size.height + 18)
        #expect(abs(restored.size.height - short.size.height) < 0.5)
        for state in [short, tall, restored] {
            #expect(abs(state.size.width - 480) < 0.5)
            #expect(abs(state.preferred.height - state.size.height) < 0.5)
            #expect(abs(state.footerBottom - 24) < 0.5)
        }
    }

    /// Records the sheet's displayed size and footer clearance after AppKit has resized and laid out the test window.
    private static func layout(
        _ window: NSWindow, sheet: FormSheetView, button: FormButton
    ) -> (size: CGSize, preferred: CGSize, footerBottom: CGFloat) {
        window.layoutIfNeeded()
        CATransaction.flush()
        window.layoutIfNeeded()
        let frame = sheet.convert(button.surface, from: button)
        return (sheet.bounds.size, window.contentViewController?.preferredContentSize ?? .zero, sheet.bounds.maxY - frame.maxY)
    }
}
