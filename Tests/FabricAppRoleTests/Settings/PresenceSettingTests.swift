import FabricAccount
import FabricAppRole
import FabricCore
import FabricJSON
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import FabricWork
import Synchronization
import Testing

/// "Show when I'm online" and the Status field share one command (`sync.setPresence` carries the presence with the
/// status), so a saved status must carry the user's last presence choice, even while the owner has not imported that
/// choice yet (DESIGN 3.24.2). Over a real account store whose choice stays `online` (the inbox double imports nothing)
/// and an inbox that holds one submission at a latch, so the order of the steps fixes the overlap, never a sleep.
@MainActor
@Suite(.scratchDirectory)
struct PresenceSettingTests {
    /// Turning the checkbox off disables the Status field, which saves what was typed while the offline command is
    /// still being recorded: the status command carries `offline`, not the stored `online`, so it does not turn
    /// presence back on, and the checkbox reads off.
    @Test func statusSavedWhilePresenceIsTurnedOffKeepsItOff() async throws {
        // Arrange
        let scene = try AppScene()
        let account = try await scene.signIn().key
        let readers = try ReaderPool(
            store: StoreLocation(root: scene.paths, account: account), connections: ReaderCount(1), profile: .host,
            sealing: scene.custodian.sealingKey(for: account))
        let inbox = PresenceInbox(holding: 0)
        let presence = PresenceSetting(readers: readers, feed: ChangeFeed(), commands: inbox)
        let work = Activity.tracked()
        let turningOff: @MainActor () async -> PresenceChoiceOutcome = { await presence.setShowOnline(false) }
        let saving: @MainActor () async -> PresenceChoiceOutcome = { await presence.setStatus("In a meeting") }
        let turnOff = work.root("test.showOnline", operation: turningOff)
        await inbox.latch.untilHeld(atLeast: 1)

        // Act
        let save = work.root("test.status", operation: saving)
        await work.quiescent()
        inbox.latch.open()
        let turnedOff = await turnOff.value
        let saved = await save.value

        // Assert
        #expect(turnedOff == .recorded)
        #expect(saved == .recorded)
        #expect(inbox.sent.map(\.presence) == [.offline, .offline])
        #expect(inbox.sent.map(\.status) == [.unchanged, .message(try PresenceStatusText("In a meeting"))])
        #expect(presence.showOnline == .hidden)
    }

    /// Turning the checkbox back on while a status is still being recorded: the setting submits its commands in the
    /// order the user made them, so the presence command comes last and the user ends up shown online, as the
    /// checkbox says.
    @Test func presenceTurnedOnWhileAStatusIsBeingSavedComesLast() async throws {
        // Arrange
        let scene = try AppScene()
        let account = try await scene.signIn().key
        let readers = try ReaderPool(
            store: StoreLocation(root: scene.paths, account: account), connections: ReaderCount(1), profile: .host,
            sealing: scene.custodian.sealingKey(for: account))
        let inbox = PresenceInbox(holding: 1)
        let presence = PresenceSetting(readers: readers, feed: ChangeFeed(), commands: inbox)
        let work = Activity.tracked()
        let saving: @MainActor () async -> PresenceChoiceOutcome = { await presence.setStatus("In a meeting") }
        let turningOn: @MainActor () async -> PresenceChoiceOutcome = { await presence.setShowOnline(true) }
        _ = await presence.setShowOnline(false)
        let save = work.root("test.status", operation: saving)
        await inbox.latch.untilHeld(atLeast: 1)

        // Act
        let turnOn = work.root("test.showOnline", operation: turningOn)
        await work.quiescent()
        inbox.latch.open()
        let saved = await save.value
        let turnedOn = await turnOn.value

        // Assert
        #expect(saved == .recorded)
        #expect(turnedOn == .recorded)
        #expect(inbox.sent.map(\.presence) == [.offline, .offline, .online])
        #expect(presence.showOnline == .shown)
    }
}

/// An inbox that records each presence command and holds the submission numbered `holding` (from 0) at a latch until
/// the test opens it; every other submission goes straight through. It imports nothing, so the store keeps its choice.
private final class PresenceInbox: CommandSubmitter {
    /// Where the held submission waits.
    let latch = ClockFreeLatch()
    /// The submission held.
    private let holding: Int
    /// Submissions so far.
    private let arrivals = Mutex(0)
    /// The commands recorded, in order.
    private let recorded = Mutex<[SetPresenceCommand]>([])

    /// An inbox holding submission `holding`.
    init(holding: Int) {
        self.holding = holding
    }

    /// The commands recorded so far.
    var sent: [SetPresenceCommand] {
        recorded.withLock { $0 }
    }

    /// Waits at the latch when this is the held submission, then records the command.
    func submit(_ command: Command) async throws(CommandSubmitFailure) -> CommandReceipt {
        let number = arrivals.withLock { count in
            defer { count += 1 }
            return count
        }
        if number == holding {
            await latch.pass()
        }
        do {
            let payload = try SetPresenceCommand(json: try JSONDocument.parse(command.payload.encoded()).root)
            recorded.withLock { $0.append(payload) }
        } catch {
            Issue.record("a command that is not a presence choice: \(command.kind)")
        }
        return CommandReceipt(id: command.id, placement: .alreadyPresent)
    }
}
