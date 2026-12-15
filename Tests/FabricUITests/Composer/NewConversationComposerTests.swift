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
    /// Choosing a recipient can swap a first-message editor for an existing room's composer.
    /// The caret line and Send target must stay in place through that swap.
    @Test(arguments: [true, false])
    func firstMessageUsesTheSameWritingLineAndSendTarget(formatting: Bool) {
        let room = ComposerControllerFixture()
        let surface = ComposerSurfaceTests.surface(room, formatting: formatting)
        let glass = surface.glassContainer.frame
        let send = surface.sendButton.frame
        let format = surface.formattingButton.frame
        let scene = StarterScene(answer: .started)
        surface.bind(scene.controller)
        ComposerSurfaceTests.lay(surface)
        #expect(surface.glassContainer.frame == glass)
        #expect(surface.sendButton.frame == send)
        #expect(surface.formattingButton.frame == format)
        scene.type("Before a first send")
        ComposerSurfaceTests.lay(surface)
        #expect(surface.glassContainer.frame == glass)
        #expect(surface.sendButton.frame == send)
        #expect(surface.formattingButton.frame == format)
        #expect(!surface.draftsButton.isEnabled)
    }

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

    /// A second press while the conversation is being started is captured, not dropped: the box empties at once, the
    /// starter is asked once, and once the conversation exists the window can take that send, with its own text and
    /// chips, to carry into the conversation.
    @Test func secondPressWhileStartingWaitsForTheConversation() async {
        // Arrange
        let gate = ComposerGate()
        let scene = StarterScene(answer: .started, gate: gate)

        // Act
        scene.type("one")
        scene.pressReturn()
        await gate.untilWaiting(1)
        scene.type("two")
        scene.controller.attach([.file(Self.file)])
        scene.pressReturn()
        let afterSecond = (text: scene.controller.textView.string, chips: scene.controller.attachments)
        gate.open()
        await scene.controller.sendsSettled()
        let waiting = scene.controller.takeWaitingSends()

        // Assert
        #expect(afterSecond.text.isEmpty && afterSecond.chips.isEmpty)
        #expect(scene.starter.messages.map { $0?.content["body"] } == ["one"])
        #expect(waiting.map(\.document) == [RichDocument(blocks: [.paragraph([.text("two")])])])
        #expect(waiting.map(\.attachments) == [[.file(Self.file)]])
        #expect(scene.controller.takeWaitingSends().isEmpty)
    }

    /// A conversation that could not be started puts back its first message and every press made meanwhile, in order,
    /// with their chips, and nothing waits any more.
    @Test func conversationNotStartedPutsBackEveryPressInOrder() async {
        // Arrange
        let gate = ComposerGate()
        let scene = StarterScene(answer: .notStarted("No."), gate: gate)

        // Act
        scene.type("one")
        scene.pressReturn()
        await gate.untilWaiting(1)
        scene.type("two")
        scene.controller.attach([.file(Self.file)])
        scene.pressReturn()
        gate.open()
        await scene.controller.sendsSettled()

        // Assert
        #expect(scene.controller.textView.string == "one\ntwo")
        #expect(scene.controller.attachments == [.file(Self.file)])
        #expect(scene.controller.takeWaitingSends().isEmpty)
    }

    /// The conversation's own composer sends what New Message's composer handed it, in order, each with its own text.
    @Test func conversationComposerSendsTheWaitingSendsInOrder() async {
        // Arrange
        let fixture = ComposerControllerFixture()
        let waiting = ["two", "three"].map { QueuedComposerSend(document: RichDocument(blocks: [.paragraph([.text($0)])]), attachments: [], mode: .new) }

        // Act
        fixture.controller.sendWaiting(waiting)
        await fixture.controller.sendsSettled()

        // Assert
        #expect(fixture.sender.sent.map { $0.content["body"] } == ["two", "three"])
    }

    /// A failure to record the queued text must keep its files with it. They cannot be
    /// uploaded and then restored for a second send.
    @Test func aFailedQueuedMessageKeepsItsChipsUntilItsTextIsRecorded() async {
        // Arrange
        let fixture = ComposerControllerFixture(failing: .diskFull)
        let text = RichDocument(blocks: [.paragraph([.text("the cover")])])
        let send = QueuedComposerSend(document: text, attachments: [.file(Self.file)], mode: .new)

        // Act
        fixture.controller.sendWaiting([send])
        await fixture.controller.sendsSettled()

        // Assert
        #expect(fixture.host.sentAttachments.isEmpty)
        #expect(fixture.controller.textView.string == "the cover")
        #expect(fixture.controller.attachments == [.file(Self.file)])
    }

    /// The photo of a first message is still being staged. A smaller, later file cannot get
    /// ahead of it, and text typed while the files are being recorded is still editable.
    @Test func queuedBatchesTakeTurnsWithoutBlockingTheEditor() async throws {
        // Arrange
        let fixture = ComposerControllerFixture()
        let first = QueuedComposerSend(document: RichDocument(blocks: []), attachments: [.file(Self.file)], mode: .new)
        let second = QueuedComposerSend(
            document: RichDocument(blocks: [.paragraph([.text("notes")])]), attachments: [.file(Self.file)], mode: .new)
        var finish: (@MainActor () -> Void)?
        let sender = fixture.sender
        var textsByBatch: [Int] = []
        fixture.host.whenRecording = { composer in
            textsByBatch.append(sender.sent.count)
            if textsByBatch.count == 1 { finish = composer.recordingFiles() }
        }

        // Act
        fixture.controller.sendWaiting([first, second])
        let before = textsByBatch
        fixture.controller.textView.setDocument(RichDocument(blocks: [.paragraph([.text("still writing")])]))
        let done = try #require(finish)
        done()
        await fixture.controller.sendsSettled()

        // Assert
        #expect(before == [0])
        #expect(textsByBatch == [0, 1])
        #expect(fixture.controller.textView.string == "still writing")
        #expect(fixture.host.sentAttachments == [[.file(Self.file)], [.file(Self.file)]])
    }

    /// A file chip of the scenarios; never opened, since the starter only records it.
    nonisolated private static let file = URL(fileURLWithPath: "/Volumes/Plans/plan.pdf")
}

/// A starter that records what it was handed and answers as told.
@MainActor
private final class RecordingStarter: ConversationStarting {
    /// Answers the confirmation so these tests can exercise the send.
    func confirmCreation(_ proceed: @escaping @MainActor () -> Void) {
        proceed()
    }

    /// The answer.
    let answer: ConversationStart
    /// Where a start waits before it answers, if anywhere.
    let gate: ComposerGate?
    /// The messages handed, in order.
    private(set) var messages: [FirstMessage?] = []
    /// The chips handed, in order.
    private(set) var attachments: [[ComposerAttachment]] = []

    /// A starter answering `answer`, once `gate` opens when there is one.
    init(answer: ConversationStart, gate: ComposerGate? = nil) {
        self.answer = answer
        self.gate = gate
    }

    /// Records, waits at the gate, and answers.
    func start(with message: FirstMessage?, attachments: [ComposerAttachment]) async -> ConversationStart {
        messages.append(message)
        self.attachments.append(attachments)
        if let gate {
            await gate.pass()
        }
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

    /// A scene whose starter answers `answer`, once `gate` opens when there is one.
    init(answer: ConversationStart, gate: ComposerGate? = nil) {
        let time = ManualTimeSource()
        starter = RecordingStarter(answer: answer, gate: gate)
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
