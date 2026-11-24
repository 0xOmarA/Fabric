import AppKit
import FabricCore
import FabricUI
import FabricVoIP
import Testing

/// Call Back in an ended call window says why it placed no call (DESIGN.md 3.25.5): each refusal shows the main window's
/// words for the same refusal of its call button in the ended window's title for 3 s, and a placed call adds no text.
/// A failure of the call itself still goes once the call ended, since the ended window says how it ended.
@MainActor
@Suite
struct CallBackOutcomeTests {
    /// Each outcome of the press and the title the ended window shows after it.
    @Test(arguments: [
        CallBackPress(answer: .refused(.anotherCall), title: "You're in another call"),
        CallBackPress(answer: .refused(.notOneToOne), title: "This conversation isn't with one other person now, so no call was placed"),
        CallBackPress(
            answer: .refused(.peerUnreadable), title: "Fabric couldn't read who is in this conversation, so no call was placed. Try again"),
        CallBackPress(answer: .refused(.needsFullAccount), title: "Guest accounts can't make calls on this server."),
        CallBackPress(answer: .refused(.belowInviteLevel), title: "This conversation's settings don't let you start a call"),
        CallBackPress(answer: .refused(.notStarted), title: "Couldn't start the call"),
        CallBackPress(answer: .placed, title: nil),
    ])
    func callBackSaysWhyNoCallWasPlaced(_ press: CallBackPress) async throws {
        // Arrange
        let actions = RecordingActions()
        actions.callBackAnswer = press.answer
        let controller = Self.controller(CallWindowContent(CallFacts.test(.ended(.remoteHangup(.leftRoom)), media: .voice), callBack: true), actions)
        controller.loadViewIfNeeded()
        let name = controller.nameCapsuleText

        // Act
        let button = try #require(controller.button(for: .callBack))
        button.performClick(nil)
        let pending = (button.isEnabled, button.accessibilityLabel())
        controller.perform(.callBack)
        let requested = await actions.next(1)
        await controller.pressesSettled()
        let title = controller.nameCapsuleText

        // Assert
        #expect(requested.count == 1 && actions.callBackCount == 1)
        #expect(!pending.0 && pending.1 == "Calling…")
        #expect(button.isEnabled)
        #expect(title == (press.title ?? name))
    }

    /// A failure text the call showed before it ended goes when it ends: the ended window shows the name, not the
    /// failure of a call that is over.
    @Test func failureOfTheCallGoesWhenItEnds() {
        // Arrange
        let controller = Self.controller(CallWindowContent(CallFacts.test(.connected(.good), media: .voice)), RecordingActions())
        controller.loadViewIfNeeded()
        controller.showFailure("Couldn't put the call on hold")
        let during = controller.statusText

        // Act
        controller.apply(CallWindowContent(CallFacts.test(.ended(.remoteHangup(.leftRoom)), media: .voice), callBack: true))
        let ended = controller.nameCapsuleText

        // Assert
        #expect(during == "Couldn't put the call on hold")
        #expect(ended != during)
    }

    /// A call window over `content` whose presses go to `actions`.
    private static func controller(_ content: CallWindowContent, _ actions: RecordingActions) -> CallViewController {
        CallViewController(
            content: content, actions: actions, surfaces: QuietSurfaces(),
            deviceMenu: CallDeviceMenu(listing: FixedCameras(list: []), choice: CallDeviceChoice()), menus: RecordingMenus(), labels: UserIdLabels())
    }
}

/// One outcome of Call Back and the title it leaves; nil leaves the peer's name.
struct CallBackPress: Sendable, CustomTestStringConvertible {
    /// How the press ended.
    let answer: CallBackOutcome
    /// The title shown after it, when it shows a refusal.
    let title: String?

    /// The outcome, for the test's name.
    var testDescription: String { "\(answer)" }
}
