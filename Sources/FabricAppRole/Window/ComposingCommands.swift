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
/// another room), and every room when the window closes (`releaseAll`) or the app quits (`stopAll`, which returns once
/// the stops are in the inbox, so they outlive the process and the owner still sends them). "Started composing" signals
/// are dropped here: EI has no pre-share entry point yet (EI 1.17 shares keys when a message is sent).
///
/// ```swift
/// let composing = ComposingCommands(commands: surface.commands, capabilities: capabilities, time: surface.time)
/// composer.signalSink = composing
/// composing.release(previousRoom)
/// ```
package final class ComposingCommands: ComposingSignalSink {
    /// The typing commands waiting to be submitted, in order, with the waits for them to be recorded.
    private let queue: TrackedStream<TypingQueueEntry>.Continuation
    /// The one task that submits them.
    private let tasks = ModelTasks()
    /// The account's announced rooms and its idle timer.
    private let ledger: TypingLedger

    /// What the account may do: a guest sends no typing notification (ES 1.4.7, DC 9.10).
    private let capabilities: LiveCapabilities
    /// Whether a room sends typing notifications: false where its Send Read Receipts switch reads off, the room's own
    /// value or, where it was never turned, the account's choice, which covers typing notifications too (DESIGN.md
    /// 3.13.2, [D17]).
    package var sendsTyping: (RoomId) -> Bool = { _ in true }
    /// Whether the window shows `room` only as a preview of a search result (the arrow keys or one click on it): typing
    /// in its message box then announces nothing, since the person only looked at the conversation. Sending is still an
    /// act of its own.
    package var isPreview: (RoomId) -> Bool = { _ in false }

    /// A sink submitting through `commands` for an account of `capabilities`, timing pauses on `time`.
    package init(commands: any CommandSubmitter, capabilities: LiveCapabilities, time: TimeSource) {
        self.capabilities = capabilities
        let pair = TrackedStream<TypingQueueEntry>.makeStream()
        let stream = pair.stream
        let queue = pair.continuation
        self.queue = queue
        ledger = TypingLedger(time: time) { room, state in
            queue.yield(.command(SetTypingCommand(room: room, typing: Self.typing(state))))
        }
        tasks.spawn {
            for await entry in stream {
                switch entry {
                case .command(let typing):
                    do {
                        _ = try await commands.submit(try Command(typing, lane: .independent, origin: .ui))
                    } catch {
                        Log.ui.notice("a typing notification was not recorded: \(cases: error)")
                    }
                case .recorded(let waiting):
                    _ = waiting.resume(returning: ())
                }
            }
        }
    }

    /// The rooms the account is announced as typing in.
    package var announcedRooms: [RoomId] {
        ledger.announced
    }

    /// Hands the typing notification to the ledger, unless the account never sends one (a guest), the room's Send Read
    /// Receipts switch reads off, or the room shows only as a search result's preview; the pre-share hint has no
    /// receiver yet. A room announced as typing before its switch went off is stopped then, at once, so others do not
    /// see "typing" until the server's own idle stop (fourth audit S-C8).
    package func deliver(_ signal: ComposingSignal, in room: RoomId) {
        guard capabilities.offers(.receiptsAndTyping), sendsTyping(room) else {
            if ledger.announced.contains(room) {
                ledger.release(room)
            }
            return
        }
        guard !isPreview(room) else {
            Log.ui.notice("a typing notification was held back: the conversation shows only as a search result's preview")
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

    /// Every composer of the account went away (the window closed): every announced room is stopped; the stops are
    /// recorded in order, after this returns.
    package func releaseAll() {
        ledger.releaseAll()
    }

    /// Quit: stops every announced room and returns once the stops went to the inbox (`recorded()`), so the process may
    /// end without losing them.
    package func stopAll() async {
        ledger.releaseAll()
        await recorded()
    }

    /// Returns once every typing command queued so far went to the inbox, recorded or refused: the commands are handed
    /// over in order, so this waits behind them on the same queue. A cancelled caller returns at once, so a hand-over
    /// that never ends leaves it free to go on (CR-W13-152); the queue still resumes the dropped wait, to no effect.
    package func recorded() async {
        await TrackedContinuation.wait(endingOnCancelWith: ()) { (resumer: TrackedResumer<Void, Never>) in
            if case .terminated = queue.yield(.recorded(resumer)) {
                _ = resumer.resume(returning: ())
            }
        }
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

/// One entry of the typing queue.
private enum TypingQueueEntry: Sendable {
    /// A typing command to submit.
    case command(SetTypingCommand)
    /// A wait to end once every entry before it was handled; the submitting task, a tracked one, resumes it.
    case recorded(TrackedResumer<Void, Never>)
}
