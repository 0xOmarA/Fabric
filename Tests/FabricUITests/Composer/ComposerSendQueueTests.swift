import AppKit
import FabricCore
import FabricJSON
import FabricPresentation
import FabricRichText
import FabricSync
import FabricUI
import FabricWork
import Testing

/// A press of Return or Send while an earlier send is still being prepared or recorded is a send like any other: what
/// the box held at the press goes, the box clears at once, and it goes once the send before it is recorded, in order
/// (the owner's ruling, 2026-11-13: a Return that does nothing, in the one place everybody types all day, is a defect).
/// A send that fails to be recorded takes the ones waiting behind it back into the box with it, in order, chips and all.
@MainActor
struct ComposerSendQueueTests {
    /// The bodies the sender received, in order.
    static func bodies(_ fixture: ComposerControllerFixture) -> [JSONValue?] {
        fixture.sender.sent.map { $0.content["body"] }
    }

    /// Two presses with different text while the first is still being recorded: the first's text leaves the box at once
    /// (no list draws its row), the second's stays until its turn, typing meanwhile waits for the empty box, and once
    /// the record opens both reach the sender in order, each with its own text, and nothing is left behind.
    @Test func secondPressWhileTheFirstIsRecordedSendsInOrder() async {
        // Arrange
        let gate = ComposerGate()
        let fixture = ComposerControllerFixture(sendGate: gate, openSends: false)

        // Act
        fixture.type("one")
        fixture.pressReturn()
        await gate.untilWaiting(1)
        let afterFirst = fixture.controller.textView.string
        fixture.type("two")
        fixture.pressReturn()
        let afterSecond = fixture.controller.textView.string
        let whileHeld = Self.bodies(fixture)
        fixture.type("three, not pressed")
        gate.open()
        await fixture.controller.sendsSettled()

        // Assert
        #expect(afterFirst.isEmpty)
        #expect(afterSecond == "two")
        #expect(whileHeld == ["one"])
        #expect(Self.bodies(fixture) == ["one", "two"])
        #expect(fixture.controller.textView.string == "three, not pressed")
    }

    /// A thread message is held while its fallback is read (the composer's preparing phase), its text still in the box:
    /// the typing and press meanwhile wait, and the second message goes after it, in the thread, with its own text.
    @Test func pressWhileAThreadMessageIsPreparedWaitsItsTurn() async throws {
        // Arrange
        let root = try EventId("$root")
        let reading = ComposerGate()
        let fixture = ComposerControllerFixture(timeline: .thread(root: root), fallback: HeldFallback(gate: reading))

        // Act
        fixture.type("first in thread")
        fixture.pressReturn()
        await reading.untilWaiting(1)
        let preparing = fixture.controller.model.phase == .preparing
        fixture.type("second in thread")
        fixture.pressReturn()
        let afterSecond = fixture.controller.textView.string
        reading.open()
        await fixture.controller.sendsSettled()

        // Assert
        #expect(preparing)
        #expect(afterSecond == "first in thread")
        #expect(Self.bodies(fixture) == ["first in thread", "second in thread"])
        #expect(fixture.sender.sent.allSatisfy { $0.thread == .thread(root: root) })
    }

    /// A send that fails to be recorded puts itself and every send waiting behind it back into the box, in order and
    /// before anything typed since, with the waiting chips back in the band; none of the waiting ones is sent.
    @Test func failedSendTakesTheWaitingOnesBackInOrder() async {
        // Arrange
        let gate = ComposerGate()
        let fixture = ComposerControllerFixture(failing: .diskFull, sendGate: gate, openSends: false)
        let photo = ComposerAttachment.file(URL(fileURLWithPath: "/photo.png"))

        // Act
        fixture.type("one")
        fixture.pressReturn()
        await gate.untilWaiting(1)
        fixture.controller.attach([photo])
        fixture.type("two")
        fixture.pressReturn()
        let chipsAfterPress = fixture.controller.attachments
        fixture.type("typed since")
        gate.open()
        await fixture.controller.sendsSettled()

        // Assert
        #expect(chipsAfterPress.isEmpty)
        #expect(Self.bodies(fixture) == ["one"])
        #expect(fixture.controller.textView.string == "one\ntwo\ntyped since")
        #expect(fixture.controller.attachments == [photo])
        #expect(fixture.controller.notice == .sendFailed(.diskFull))
        #expect(fixture.host.sentAttachments.isEmpty)
    }

    /// A reply is one send: a press after it, before it is recorded, sends a plain message, not a second reply.
    @Test func pressAfterAReplyIsNotASecondReply() async throws {
        // Arrange
        let gate = ComposerGate()
        let fixture = ComposerControllerFixture(sendGate: gate, openSends: false)
        let original = try EventId("$original")
        #expect(fixture.controller.beginReply(to: original, thread: .main))

        // Act
        fixture.type("the reply")
        fixture.pressReturn()
        await gate.untilWaiting(1)
        fixture.type("a new message")
        fixture.pressReturn()
        gate.open()
        await fixture.controller.sendsSettled()

        // Assert
        let sent = fixture.sender.sent
        #expect(Self.bodies(fixture) == ["the reply", "a new message"])
        #expect(sent.first?.content["m.relates_to"] != nil)
        #expect(sent.last?.content["m.relates_to"] == nil)
    }

    /// Send pressed while an input method is composing commits the composition and sends it; Return there only commits.
    @Test func sendWhileComposingCommitsAndSends() async {
        // Arrange
        let fixture = ComposerControllerFixture()
        let surface = ComposerSurfaceTests.surface(fixture)
        let view = fixture.controller.textView
        view.setMarkedText("にほん", selectedRange: NSRange(location: 3, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))

        // Act
        let marked = view.hasMarkedText()
        surface.sendButton.performClick(nil)
        await fixture.controller.sendsSettled()

        // Assert
        #expect(marked)
        #expect(!view.hasMarkedText())
        #expect(Self.bodies(fixture) == ["にほん"])
        #expect(view.string.isEmpty)
    }
}

/// A thread's fallback that is read only once the test opens its gate, holding the composer in its preparing phase.
final class HeldFallback: ThreadFallbackReading {
    /// Where reads wait.
    let gate: ComposerGate

    /// A fallback waiting at `gate`.
    init(gate: ComposerGate) {
        self.gate = gate
    }

    /// Waits at the gate, then answers the thread's root.
    func target(inThreadOf root: EventId, in room: RoomId) async -> ThreadFallbackTarget {
        await gate.pass()
        return .root
    }
}
