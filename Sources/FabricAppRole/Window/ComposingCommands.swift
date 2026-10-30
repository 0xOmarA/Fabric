package import FabricCore
package import FabricPresentation
internal import FabricStore
internal import FabricSync
package import FabricUI
package import FabricWork
internal import os

/// Where the composers of one account deliver their composing signals (ES 1.8.6 rule 11): each typing notification
/// becomes a `SetTypingCommand` in the account's inbox (DC 12.1 `sync.typing`), submitted in the order the composer
/// produced them, so a stop never overtakes the start it ends.
///
/// The composer already spaces typing notifications (`TypingPolicy`: starts at most one per 4 s, each followed by at
/// most one stop), so one command per notification is cheap; the owner coalesces whatever queues up per room. The
/// account's `TypingLedger` stands between the composers and the commands: it stops a room the user paused in (5 s
/// after the last keystroke, on the account's clock), a room left for another (`release`, called when the window shows
/// another room), and every room when the window closes or the app quits (`releaseAll`). "Started composing" signals
/// are dropped here: EI has no pre-share entry point yet (EI 1.17 shares keys when a message is sent).
///
/// ```swift
/// let composing = ComposingCommands(commands: surface.commands, capabilities: capabilities, time: surface.time)
/// composer.signalSink = composing
/// composing.release(previousRoom)
/// ```
package final class ComposingCommands: ComposingSignalSink {
    /// The typing commands waiting to be submitted, in order.
    private let queue: AsyncStream<SetTypingCommand>.Continuation
    /// The one task that submits them.
    private let tasks = ModelTasks()
    /// The account's announced rooms and its idle timer.
    private let ledger: TypingLedger

    /// What the account may do: a guest sends no typing notification (ES 1.4.7, DC 9.10).
    private let capabilities: LiveCapabilities

    /// A sink submitting through `commands` for an account of `capabilities`, timing pauses on `time`.
    package init(commands: any CommandSubmitter, capabilities: LiveCapabilities, time: TimeSource) {
        self.capabilities = capabilities
        let (stream, queue) = AsyncStream.makeStream(of: SetTypingCommand.self)
        self.queue = queue
        ledger = TypingLedger(time: time) { room, state in
            queue.yield(SetTypingCommand(room: room, typing: Self.typing(state)))
        }
        tasks.spawn {
            for await typing in stream {
                do {
                    _ = try await commands.submit(try Command(typing, lane: .independent, origin: .ui))
                } catch {
                    Log.ui.notice("a typing notification was not recorded: \(String(describing: error), privacy: .public)")
                }
            }
        }
    }

    /// The rooms the account is announced as typing in.
    package var announcedRooms: [RoomId] {
        ledger.announced
    }

    /// Hands the typing notification to the ledger, unless the account never sends one (a guest); the pre-share hint
    /// has no receiver yet.
    package func deliver(_ signal: ComposingSignal, in room: RoomId) {
        guard capabilities.offers(.receiptsAndTyping) else {
            return
        }
        switch signal {
        case .typing(let state):
            ledger.deliver(state, in: room)
        case .startedComposing:
            break
        }
    }

    /// The composer of `room` was typed in: the ledger times its pause.
    package func typed(in room: RoomId, by composer: any TypingComposer, stopsAt deadline: TypingStopDeadline) {
        ledger.typed(in: room, by: composer, stopsAt: deadline)
    }

    /// The composer of `room` went away (the window shows another room): a typing it announced is stopped.
    package func release(_ room: RoomId) {
        ledger.release(room)
    }

    /// Every composer of the account went away (the window closed, the app quits): every announced room is stopped.
    package func releaseAll() {
        ledger.releaseAll()
    }

    /// The command's typing state of a policy's.
    nonisolated private static func typing(_ state: TypingState) -> OwnTyping {
        switch state {
        case .typing: .typing
        case .stopped: .stopped
        }
    }

    /// Ends the queue; the task root cancels the submitter with this sink.
    isolated deinit {
        queue.finish()
    }
}
