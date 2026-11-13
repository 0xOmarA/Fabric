import AppKit
import FabricAccount
import FabricAppRole
import FabricCore
import FabricE2EE
import FabricRuntime
import FabricTestScratchTesting
import FabricTestTime
import FabricWork
import Foundation
import Synchronization
import Testing

/// A quit closes a waiting verification sheet through its own close, which cancels the flow at the other device, and
/// the cancel must be recorded before the accounts yield: once this process yields, the cancel is the next owner's to
/// send, and a cancel recorded only after the app ended is never sent (row A15: the other device waited for a Mac that
/// had quit). The cancel's recording is held at a latch here, so a quit that yields without waiting for it does so while
/// the test watches.
@MainActor
@Suite(.scratchDirectory, .serialized)
struct QuitVerificationCancelTests {
    /// Quit with a flow's sheet open: while the cancel's recording is held, the quit has not yielded the account; once
    /// it is let go, the cancel is recorded while this process still owns the account, and then the account yields and
    /// the run ends.
    @Test func aQuitYieldsOnlyOnceTheCancelOfAClosedFlowIsRecorded() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1) { scene, account in
            try await VerificationCompositionTests.placeRequest(in: scene, account: account)
        }
        await open.waitUntilOwned()
        await open.scene.settle { open.window.verificationSheet.model != nil }
        let coordinator = try #require(open.composition.process?.runtime.coordinator)
        let key = open.account.key
        let held = HeldRecording(commands: open.session.surface.commands) { await coordinator.runtime(of: key) != nil }
        open.session.verifications.gateway = InboxVerifications(commands: held)

        // Act
        open.composition.takeDownForQuit(everything: false)
        await held.latch.untilHeld(atLeast: 1)
        let quitting = open.scene.begin("test.quit") { await open.composition.quit() }
        _ = await open.scene.rest()
        let ownedWhileHeld = await coordinator.runtime(of: key) != nil
        let recordedWhileHeld = held.ownedAtEachRecording
        held.latch.open()
        let progress = await open.scene.result(of: quitting)
        await open.scene.settle { open.composition.phase == .ended }
        let ownedAfter = await coordinator.runtime(of: key) != nil
        let recorded = held.ownedAtEachRecording
        await open.close()

        // Assert
        #expect(ownedWhileHeld)
        #expect(recordedWhileHeld.isEmpty)
        #expect(progress == .stopping)
        #expect(recorded == [true])
        #expect(!ownedAfter)
    }
}

/// A submitter that holds each command at `latch`, then notes whether this process still owns the account (`owned`) and
/// records the command through the account's own submitter.
final class HeldRecording: CommandSubmitter {
    /// Where each command waits.
    let latch = ClockFreeLatch()
    /// The account's own submitter.
    private let commands: any CommandSubmitter
    /// Whether this process owns the account now.
    private let owned: @Sendable () async -> Bool
    /// Whether it did as each command was recorded, in order.
    private let notes = Mutex<[Bool]>([])

    /// Holds the commands for `commands`, reading ownership through `owned`.
    init(commands: any CommandSubmitter, owned: @escaping @Sendable () async -> Bool) {
        self.commands = commands
        self.owned = owned
    }

    /// Whether this process owned the account as each command passed the latch and was recorded.
    var ownedAtEachRecording: [Bool] {
        notes.withLock { $0 }
    }

    /// Waits at the latch, notes the ownership, then records `command`.
    func submit(_ command: Command) async throws(CommandSubmitFailure) -> CommandReceipt {
        await latch.pass()
        let isOwned = await owned()
        notes.withLock { $0.append(isOwned) }
        return try await commands.submit(command)
    }
}
