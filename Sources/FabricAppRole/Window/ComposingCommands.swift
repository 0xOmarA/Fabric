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
/// most one stop), so one command per notification is cheap; the owner coalesces whatever queues up per room. "Started composing" signals are dropped
/// here: EI has no pre-share entry point yet (EI 1.17 shares keys when a message is sent).
///
/// ```swift
/// let composing = ComposingCommands(commands: surface.commands, capabilities: capabilities)
/// composer.signalSink = composing
/// ```
package final class ComposingCommands: ComposingSignalSink {
    /// The typing commands waiting to be submitted, in order.
    private let queue: AsyncStream<SetTypingCommand>.Continuation
    /// The one task that submits them.
    private let tasks = ModelTasks()

    /// What the account may do: a guest sends no typing notification (ES 1.4.7, DC 9.10).
    private let capabilities: LiveCapabilities

    /// A sink submitting through `commands` for an account of `capabilities`.
    package init(commands: any CommandSubmitter, capabilities: LiveCapabilities) {
        self.capabilities = capabilities
        let (stream, queue) = AsyncStream.makeStream(of: SetTypingCommand.self)
        self.queue = queue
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

    /// Queues the command of a typing notification, unless the account never sends one (a guest); the pre-share hint
    /// has no receiver yet.
    package func deliver(_ signal: ComposingSignal, in room: RoomId) {
        guard capabilities.offers(.receiptsAndTyping) else {
            return
        }
        switch signal {
        case .typing(.typing):
            queue.yield(SetTypingCommand(room: room, typing: .typing))
        case .typing(.stopped):
            queue.yield(SetTypingCommand(room: room, typing: .stopped))
        case .startedComposing:
            break
        }
    }

    /// Ends the queue; the task root cancels the submitter with this sink.
    isolated deinit {
        queue.finish()
    }
}
