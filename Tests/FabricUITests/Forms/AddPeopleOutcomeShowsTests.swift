import AppKit
import FabricComponents
import FabricCore
import FabricPresentation
import FabricSearch
import FabricStrings
import FabricTestTime
import QuartzCore
import Testing

@testable import FabricUI

/// Ledger A69 and C-88: a search typed into Add People that finds nobody, or whose directory lookup fails, showed only an
/// empty strip under the field, with no words, while New Message answered the same search with a reason. The panel's
/// line, and Try Again after a failure, must show whole inside the sheet's scrolling body once the window has laid out.
@MainActor
@Suite
struct AddPeopleOutcomeShowsTests {
    /// What the directory answers.
    enum Answer: String, CaseIterable, Sendable, CustomTestStringConvertible {
        /// Nobody matches.
        case nobody
        /// The directory refuses the lookup.
        case failed

        var testDescription: String { rawValue }
    }

    /// The outcome's line (and Try Again after a failure) lies inside the visible part of the sheet's body.
    @Test(arguments: Answer.allCases)
    func theSearchOutcomeShowsWhole(_ answer: Answer) async throws {
        // Arrange
        var script = ScriptedRoomGateways.Script()
        script.people = { _ in PeopleSearchResult(people: [], serverFailure: answer == .failed ? .failed(.serverTransient) : nil) }
        let gateways = ScriptedRoomGateways(script)
        let model = InviteModel(room: try RoomId("!plans:example.org"), inviter: gateways, people: gateways, time: ManualTimeSource().timeSource)
        let controller = InviteSheetController(model: model, title: nil, server: "example.org") {}
        let window = SheetWindow(contentViewController: controller)
        window.isReleasedWhenClosed = false
        window.setContentSize(controller.preferredContentSize)
        defer { window.close() }
        Self.layout(window)
        let box = try #require(DirectoryPointerTests.views(of: PeopleFieldBox.self, in: controller.view).first)
        let viewport = try #require(controller.sheet?.body.arrangedSubviews.first as? AppKitFormViewport)

        // Act
        box.tokens.text = "nobodyhere"
        box.tokens.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: box.tokens.input))
        await model.suggestions.settled()
        Self.layout(window)
        let expected = answer == .failed ? L10n.peopleSearchDirectoryFailed(server: "example.org") : L10n.peopleSearchNoMatch(server: "example.org")
        let line = DirectoryPointerTests.views(of: NSTextField.self, in: viewport).first { $0.stringValue == expected }
        let retry = DirectoryPointerTests.views(of: NSButton.self, in: viewport).first { $0.title == L10n.designTryAgain() }
        let visible = viewport.contentView.bounds.insetBy(dx: -0.5, dy: -0.5)

        // Assert
        let shown = try #require(line, "the panel holds no line saying \(expected)")
        let lineFrame = shown.convert(shown.bounds, to: viewport.contentView)
        #expect(visible.contains(lineFrame), "the line \(lineFrame) is cut by the body's visible part \(visible)")
        if answer == .failed {
            let button = try #require(retry, "the failure offers no Try Again")
            let buttonFrame = button.convert(button.bounds, to: viewport.contentView)
            #expect(visible.contains(buttonFrame), "Try Again \(buttonFrame) is cut by the body's visible part \(visible)")
        } else {
            #expect(retry == nil, "a search that found nobody offers Try Again")
        }
    }

    /// Lays the window out as its next display cycle would, including the resize its controller asks for.
    static func layout(_ window: NSWindow) {
        window.layoutIfNeeded()
        CATransaction.flush()
        window.layoutIfNeeded()
    }
}
