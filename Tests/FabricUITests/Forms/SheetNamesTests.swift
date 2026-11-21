import AppKit
import FabricComponents
import FabricCore
import FabricRuntime
import FabricUI
import Testing

/// Every sheet names itself for VoiceOver by what it shows (`SheetWindow`): AppKit gives an attached sheet no
/// accessibility name, so each sheet the app builds is a `SheetWindow` titled by its content, and a SwiftUI sheet names
/// the window it lands in (through `SheetShell`). What a reader from outside gets is checked on the real app by
/// row K6N (scripts/acceptance/rows_k6n_sheets.py); these check the sheets are built that way. No window is shown.
@MainActor
@Suite(.serialized)
struct SheetNamesTests {
    /// A sheet window answers its current title as its accessibility title and label, and follows its controller's
    /// title as it changes (a sign-in page's, a first-run page's).
    @Test func sheetWindowAnswersItsCurrentTitle() {
        // Arrange
        let controller = NSViewController()
        controller.view = NSView(frame: CGRect(x: 0, y: 0, width: 200, height: 100))
        controller.title = "Change Password"
        let window = SheetWindow(contentViewController: controller)
        let first = (window.accessibilityTitle(), window.accessibilityLabel())

        // Act
        controller.title = "Password Changed"

        // Assert
        #expect(first.0 == "Change Password")
        #expect(first.1 == "Change Password")
        #expect(window.accessibilityTitle() == "Password Changed")
        #expect(window.accessibilityLabel() == "Password Changed")
    }

    /// The sheets the app builds are sheet windows (their builders' types say so) named by what they show: a sign-in
    /// page's dialog by the page, a prompt by its question, the details sheet by the room and then by the page pushed on
    /// it, the quit dialog by its title.
    @Test func everyBuiltSheetIsASheetWindowNamedByWhatItShows() async throws {
        // Arrange
        let page = NSViewController()
        page.view = NSView(frame: CGRect(x: 0, y: 0, width: 520, height: 300))
        page.title = "Confirm It's You"
        let prompt = PromptSheet(
            question: PromptQuestion(title: "Leave Design Review?", detail: "You can join again later.", confirm: "Leave", cancel: "Cancel"))
        let details = DetailsSheetController(content: DetailsSheetTests.roomContent(), settings: nil) { _ in }
        let loginItem = try QuitAlertTests.concern(1, "@ada:example.org", .loginItemNeedsApproval)
        let quitModel = try #require(await QuitSheetModel.prepare(concerns: [loginItem], suppression: RecordingSuppression()))

        // Act
        let dialog = FormHosting.dialogWindow(page)
        let promptWindow = prompt.window
        let detailsWindow = details.makeWindow(windowHeight: 900)
        let aboutRoom = detailsWindow.accessibilityTitle()
        details.loadViewIfNeeded()
        details.push(DetailsPage(title: "Encryption", body: NSView()))
        let onPage = detailsWindow.accessibilityTitle()
        details.pop()
        let quit = QuitAlertTests.dialog(quitModel).window

        // Assert
        #expect(dialog.accessibilityTitle() == "Confirm It's You")
        #expect(promptWindow.accessibilityTitle() == "Leave Design Review?")
        #expect(aboutRoom == "Design Review")
        #expect(onPage == "Encryption")
        #expect(detailsWindow.accessibilityTitle() == "Design Review")
        #expect(quit.accessibilityTitle()?.isEmpty == false)
    }

    /// The first-run sheet's controller is titled by the page it shows, which its sheet window then answers.
    @Test func firstRunIsTitledByItsPage() {
        // Arrange
        let plan = FirstRunPlan(user: "@noor:example.org", hasIdentityWithOtherDevices: false, hasRecovery: false)
        let expected = plan.page(plan.steps.first ?? .done).title

        // Act
        let controller = FirstRunController(plan: plan, appIcon: nil, options: .fixed(.standard))
        let window = SheetWindow(contentViewController: controller)

        // Assert
        #expect(!expected.isEmpty)
        #expect(controller.title == expected)
        #expect(window.accessibilityTitle() == expected)
    }

    /// A SwiftUI sheet's content names the window it joins, and the name follows its title.
    @Test func sheetNameViewNamesTheWindowItJoins() {
        // Arrange
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 300, height: 200), styleMask: [.titled], backing: .buffered, defer: true)
        let marker = SheetNameView(name: "Enter Recovery Key")

        // Act
        window.contentView?.addSubview(marker)
        let joined = (window.accessibilityTitle(), window.accessibilityLabel())
        marker.name = "Recovery Key Accepted"

        // Assert
        #expect(joined.0 == "Enter Recovery Key")
        #expect(joined.1 == "Enter Recovery Key")
        #expect(window.accessibilityTitle() == "Recovery Key Accepted")
    }

    /// A message and an alert are named by what they say: a file the server refused as too large is explained by such a
    /// message (`inform`).
    @Test func aMessageAndAnAlertAreNamedByWhatTheySay() {
        // Arrange
        let message = PromptSheet(message: "The server refused the file because it is too large", ok: "OK")
        let alert = PromptSheet(alert: "Upload Cancelled", detail: "The file was not sent.", ok: "OK", other: nil)

        // Act
        let messageWindow = message.window
        let alertWindow = alert.window

        // Assert
        #expect(messageWindow.accessibilityTitle() == "The server refused the file because it is too large")
        #expect(alertWindow.accessibilityTitle() == "Upload Cancelled")
    }

    /// A form sheet presented as a view controller's sheet (Room Settings' Name, Topic, Who Can Join and Who Can Read
    /// History, `presentSheet`) names the window AppKit builds for it by the sheet's title, and follows a step's.
    @Test func aPresentedFormSheetNamesTheWindowAppKitBuilds() {
        // Arrange
        let controller = FormSheetController()
        let window = NSWindow(contentViewController: controller)

        // Act
        controller.show(FormSheetView(width: 400, title: "Edit Topic", body: [], buttons: []))
        let first = (window.accessibilityTitle(), window.accessibilityLabel())
        controller.show(FormSheetView(width: 400, title: "Who Can Join", body: [], buttons: []))

        // Assert
        #expect(!(window is SheetWindow))
        #expect(first.0 == "Edit Topic")
        #expect(first.1 == "Edit Topic")
        #expect(window.accessibilityTitle() == "Who Can Join")
    }
}
