import AppKit
import FabricCore
import FabricJSON
import FabricPresentation
import FabricRichText
import FabricSync
import FabricTestTime
import FabricUI
import FabricWork
import Testing

/// New Message's composer before its conversation exists (DESIGN.md 3.17.1): its first send hands the message and the
/// attachment chips to the window's starter and sends nothing itself; when the conversation could not be started, the
/// text and the chips come back with the reason, and a second send waits while one is being started.
@MainActor
@Suite
struct NewConversationComposerTests {
    /// Return hands the typed text, as the first message's `m.room.message` content, and the chips to the starter; the
    /// composer empties and reports the send.
    @Test func firstSendHandsTheMessageAndTheChipsToTheStarter() async {
        // Arrange
        let scene = StarterScene(answer: .started)
        scene.type("hello there")
        scene.controller.attach([.file(Self.file)])

        // Act
        scene.pressReturn()
        await scene.controller.sendsSettled()

        // Assert
        #expect(scene.starter.messages.map { $0?.content["body"] } == ["hello there"])
        #expect(scene.starter.messages.map { $0?.content["msgtype"] } == ["m.text"])
        #expect(scene.starter.attachments == [[.file(Self.file)]])
        #expect(scene.controller.textView.string.isEmpty)
        #expect(scene.controller.attachments.isEmpty)
        #expect(scene.sent == 1)
    }

    /// A send of chips alone starts the conversation with no message.
    @Test func attachmentOnlySendStartsWithNoMessage() async {
        // Arrange
        let scene = StarterScene(answer: .started)
        scene.controller.attach([.file(Self.file)])

        // Act
        scene.pressReturn()
        await scene.controller.sendsSettled()

        // Assert
        #expect(scene.starter.messages.count == 1)
        #expect(scene.starter.messages.first.map { $0 == nil } == true)
        #expect(scene.starter.attachments == [[.file(Self.file)]])
    }

    /// The server did not make the conversation: the text and the chips are back, the notice says why, nothing reports
    /// a send.
    @Test func conversationNotStartedPutsTheTextAndTheChipsBack() async {
        // Arrange
        let scene = StarterScene(answer: .notStarted("That person does not accept invitations from you."))
        scene.type("hello there")
        scene.controller.attach([.file(Self.file)])

        // Act
        scene.pressReturn()
        await scene.controller.sendsSettled()

        // Assert
        #expect(scene.controller.textView.string == "hello there")
        #expect(scene.controller.attachments == [.file(Self.file)])
        #expect(scene.controller.notice == .conversationNotStarted("That person does not accept invitations from you."))
        #expect(scene.sent == 0)
    }

    /// The inbox could not record the creation: the text is back with the store's notice.
    @Test func creationNotRecordedPutsTheTextBackWithTheStoresNotice() async {
        // Arrange
        let scene = StarterScene(answer: .notRecorded(.diskFull))
        scene.type("hello there")

        // Act
        scene.pressReturn()
        await scene.controller.sendsSettled()

        // Assert
        #expect(scene.controller.textView.string == "hello there")
        #expect(scene.controller.notice == .sendFailed(.diskFull))
    }

    /// An empty composer with no chips starts nothing.
    @Test func emptySendStartsNothing() async {
        // Arrange
        let scene = StarterScene(answer: .started)

        // Act
        scene.pressReturn()
        await scene.controller.sendsSettled()

        // Assert
        #expect(scene.starter.messages.isEmpty)
        #expect(scene.sent == 0)
    }

    /// A file chip of the scenarios; never opened, since the starter only records it.
    nonisolated private static let file = URL(fileURLWithPath: "/Volumes/Plans/plan.pdf")
}

/// A starter that records what it was handed and answers as told.
@MainActor
private final class RecordingStarter: ConversationStarting {
    /// The answer.
    let answer: ConversationStart
    /// The messages handed, in order.
    private(set) var messages: [FirstMessage?] = []
    /// The chips handed, in order.
    private(set) var attachments: [[ComposerAttachment]] = []

    /// A starter answering `answer`.
    init(answer: ConversationStart) {
        self.answer = answer
    }

    /// Records and answers.
    func start(with message: FirstMessage?, attachments: [ComposerAttachment]) async -> ConversationStart {
        messages.append(message)
        self.attachments.append(attachments)
        return answer
    }
}

/// New Message's composer over a recording starter.
@MainActor
private final class StarterScene {
    /// The composer.
    let controller: ComposerController
    /// The starter.
    let starter: RecordingStarter
    /// The host.
    let host = RecordingComposerHost()
    /// How often the composer reported a send.
    private(set) var sent = 0

    /// A scene whose starter answers `answer`.
    init(answer: ConversationStart) {
        let time = ManualTimeSource()
        starter = RecordingStarter(answer: answer)
        controller = ComposerController(
            configuration: ComposerConfiguration(
                model: ComposerModel(newConversationOf: ComposerModelFixtures.me), draftKey: nil, drafts: UnsavedDrafts(),
                suggestions: ListSuggestions(names: []), time: time.timeSource, presentation: .offscreen(SurfaceRecorder())))
        controller.host = host
        controller.starter = starter
        controller.onSent = { [weak self] in self?.sent += 1 }
    }

    /// Types `text` one committed character at a time.
    func type(_ text: String) {
        for character in text {
            controller.textView.insertText(String(character), replacementRange: NSRange(location: NSNotFound, length: 0))
        }
    }

    /// Presses Return.
    func pressReturn() {
        controller.textView.doCommand(by: #selector(NSResponder.insertNewline(_:)))
    }
}
