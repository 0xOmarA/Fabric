import AppKit
import FabricComponents
import FabricCore
import FabricTestTime
import FabricTestViews
import QuartzCore
import SwiftUI
import Testing

@testable import FabricUI

/// Geometry checks for AppKit and SwiftUI forms that change size in place.
@MainActor
struct FormSheetFittingTests {
    /// Details and reference dialogs should regain their preferred height when the parent grows again.
    @Test func aLateResizeNotificationDoesNotReplaceTheDialogHeight() {
        let size = CGSize(width: 580, height: 736)
        let parent = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 960, height: 825), styleMask: .borderless, backing: .buffered, defer: false)
        let sheet = SheetWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: .borderless, backing: .buffered, defer: false)
        sheet.isReleasedWhenClosed = false
        parent.isReleasedWhenClosed = false
        defer {
            sheet.dismissPresented(.cancel)
            sheet.close()
            parent.close()
        }
        sheet.centeredSize = size
        sheet.beginCentered(on: parent, orderFront: false)
        parent.setContentSize(CGSize(width: 472, height: 480))
        NotificationCenter.default.post(name: NSWindow.didResizeNotification, object: sheet)
        #expect(sheet.frame.height < 480)
        parent.setContentSize(CGSize(width: 960, height: 825))
        #expect(sheet.frame.size == size)
        sheet.setContentSize(CGSize(width: size.width, height: 560))
        NotificationCenter.default.post(name: NSWindow.didResizeNotification, object: sheet)
        #expect(sheet.centeredSize?.height == 560)
    }

    /// Showing the address on step two can make the content taller than a compact parent.
    /// Resizing must fit the scrolling region, never pit a required form height against the window.
    @Test func createRoomResizesTheScrollingBodyAndRestoresItsHeight() throws {
        let offer = RoomCreationOffer(spaceMembers: .offered, coCreators: .offered, requests: .offered, spaceMembersOrRequests: .offered)
        let model = CreateRoomModel(creator: ScriptedRoomGateways(), offer: offer, time: ManualTimeSource().timeSource)
        let space = ScopeSpace(id: try RoomId("!studio:example.org"), name: "Studio")
        let form = CreateRoomSheetController(model: model, context: NewRoomContext(joinedSpaces: [space], server: "example.org"))
        let parent = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1050, height: 810), styleMask: .borderless, backing: .buffered, defer: false)
        let child = SheetWindow(contentViewController: form)
        child.styleMask = [.titled, .fullSizeContentView]
        child.titlebarAppearsTransparent = true
        child.titleVisibility = .hidden
        child.isReleasedWhenClosed = false
        parent.isReleasedWhenClosed = false
        defer {
            child.dismissPresented(.cancel)
            child.close()
            parent.close()
        }
        child.centeredSize = form.preferredContentSize
        child.usesSlackOverlay = true
        child.beginCentered(on: parent, orderFront: false)
        var draft = NewRoomDraft()
        draft.name = "Studio Events"
        draft.rule = .public
        form.prefill(draft, step: 2)
        child.layoutIfNeeded()
        let tall = child.frame.height
        let sheet = try #require(form.sheet)
        let viewport = try #require(sheet.body.arrangedSubviews.first as? AppKitFormViewport)
        let next = try #require(sheet.buttons.last)

        for _ in 0..<3 {
            parent.setContentSize(CGSize(width: 472, height: 480))
            child.layoutIfNeeded()
            #expect(parent.frame.contains(child.frame))
            #expect(child.frame.height <= 480 - AppKitFormLayout.Modal.overlayTop - AppKitFormLayout.Modal.overlaySide)
            #expect(viewport.documentView?.bounds.height ?? 0 > viewport.contentSize.height)
            #expect(next.visibleRect.height == next.bounds.height && next.bounds.height > 0)
            parent.setContentSize(CGSize(width: 1050, height: 810))
            child.layoutIfNeeded()
            #expect(abs(child.frame.height - tall) < 1 && tall > 480)
        }
    }

    /// The hint fits in the editing area and clears when it no longer applies.
    @Test(arguments: DesignAppearance.allCases)
    func addPeopleShowsAndClearsTheGuestHintWithoutMovingTheActions(appearance: DesignAppearance) throws {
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

        let startedDisabled = !action.isEnabled
        controller.prefill([local])
        let noHint = Self.layout(window, sheet: sheet, button: action)
        controller.prefill([remote])
        let withHint = Self.layout(window, sheet: sheet, button: action)
        let hint = try #require(TestViews.all(NSTextField.self, in: sheet).first { $0.stringValue == FormsCopy.guestInviteHint })
        #expect(!hint.isHiddenOrHasHiddenAncestor && hint.visibleRect.contains(hint.bounds))
        let guestCanSubmit = action.isEnabled
        controller.prefill([local])
        let cleared = Self.layout(window, sheet: sheet, button: action)
        #expect(TestViews.all(NSTextField.self, in: sheet).allSatisfy { $0.stringValue != FormsCopy.guestInviteHint })
        controller.prefill([])

        #expect(controller.sheet === sheet)
        #expect(startedDisabled && guestCanSubmit && !action.isEnabled)
        #expect(withHint.size == noHint.size && cleared.size == noHint.size)
        for state in [noHint, withHint, cleared] {
            #expect(abs(state.size.width - 520) < 0.5)
            #expect(abs(state.preferred.height - state.size.height) < 0.5)
            #expect(abs(state.footerBottom - 24) < 0.5)
        }
    }

    /// New detail can wrap to multiple lines while the user is typing. A stale preferred height or replacing the
    /// field when the prompt's detail changes fails this test.
    @Test func promptRefitsItsDetailAndKeepsTheField() throws {
        let detail = "Choose a conversation."
        let field = FormTextBox(placeholder: "Conversation")
        let controller = PromptSheet(
            question: PromptQuestion(title: "Move the message", detail: detail, confirm: "Move", cancel: "Cancel"),
            field: field)
        let window = controller.window
        defer { window.close() }
        let sheet = try #require(controller.sheet)
        let action = try #require(controller.confirmButton)

        field.text = "Planning"
        let short = Self.layout(window, sheet: sheet, button: action)
        controller.showDetail(String(repeating: "Choose a conversation that allows messages. ", count: 4))
        let tall = Self.layout(window, sheet: sheet, button: action)
        controller.showDetail(detail)
        let restored = Self.layout(window, sheet: sheet, button: action)

        #expect(controller.sheet === sheet && controller.field === field)
        #expect(field.text == "Planning")
        #expect(tall.size.height >= short.size.height + 18)
        #expect(abs(restored.size.height - short.size.height) < 0.5)
        for state in [short, tall, restored] {
            #expect(abs(state.size.width - 480) < 0.5)
            #expect(abs(state.preferred.height - state.size.height) < 0.5)
            #expect(abs(state.footerBottom - AppKitFormLayout.Dialog.bottom) < 0.5)
        }
    }

    /// A native sheet window follows the same SwiftUI view as its notice appears and then clears.
    @Test func swiftUISheetWindowGrowsAndShrinksWithItsContent() {
        let host = FormSheetHostingController(rootView: FittedSample(expanded: false), title: "Choose a conversation")
        let window = SheetWindow(fitting: host)
        window.isReleasedWhenClosed = false
        defer { window.close() }

        let short = Self.layoutSwiftUI(window)
        host.rootView = FittedSample(expanded: true)
        let expanded = Self.layoutSwiftUI(window)
        host.rootView = FittedSample(expanded: false)
        let restored = Self.layoutSwiftUI(window)

        #expect(short.width == 520)
        #expect(expanded.height == short.height + 64)
        #expect(restored == short)
    }

    /// Lets AppKit flush its own layout without measuring or changing the window in the fixture.
    private static func layoutSwiftUI(_ window: SheetWindow) -> CGSize {
        window.layoutIfNeeded()
        CATransaction.flush()
        window.layoutIfNeeded()
        return window.contentRect(forFrameRect: window.frame).size
    }

    /// One mounted shell with an inline notice controlled by view state.
    private struct FittedSample: View {
        /// Whether the body includes the notice.
        let expanded: Bool

        /// An ordinary dialog with a notice after the nearest field.
        var body: some View {
            FormSheet("Choose a conversation", close: {}) {
                Color.clear.frame(width: 160, height: 32)
                if expanded {
                    Color.clear.frame(width: 160, height: 52)
                }
            } footer: {
                Text("Done").frame(height: 28)
            }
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
