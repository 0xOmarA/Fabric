package import FabricCore
package import FabricStore
internal import os

/// The `CommandSubmitter` of every process: appends to the account's power-safe inbox, then wakes the owner
/// (backbone 4.2, 3.4).
///
/// After the inbox commit it posts `ProcessSignals.commandsSubmitted(account)` for an owner in another process
/// and pulls `localImports`, so an owner in this process imports at once without waiting for the round trip
/// through the distributed notification centre.
///
/// ```swift
/// let submitter = InboxCommandSubmitter(inbox: inbox, account: account, role: .agent, signals: signals,
///                                       localImports: trigger)
/// let receipt = try await submitter.submit(command)
/// ```
package struct InboxCommandSubmitter: CommandSubmitter {
    /// The account's inbox.
    private let inbox: InboxWriter
    /// The account, named in the cross-process signal.
    private let account: AccountKey
    /// The role recorded in `command.origin`.
    private let role: ProcessRole
    /// The cross-process wakeups.
    private let signals: any ProcessSignals
    /// The in-process importer's wakeup.
    private let localImports: ImportTrigger

    /// A submitter for one account in a process of `role`.
    package init(
        inbox: InboxWriter, account: AccountKey, role: ProcessRole, signals: any ProcessSignals,
        localImports: ImportTrigger
    ) {
        self.inbox = inbox
        self.account = account
        self.role = role
        self.signals = signals
        self.localImports = localImports
    }

    /// Durably records a command, then wakes the owner wherever it runs.
    package func submit(_ command: Command) async throws(CommandSubmitFailure) -> CommandReceipt {
        let placement: InboxAppend
        do {
            placement = try await inbox.append(command.inboxCommand(writtenBy: role))
        } catch {
            Log.intents.error(
                "command \(command.id.description, privacy: .public) not recorded: \(String(describing: error), privacy: .public)")
            throw CommandSubmitFailure(error)
        }
        signals.post(.commandsSubmitted(account))
        localImports.pull()
        return CommandReceipt(id: command.id, placement: placement)
    }
}

/// The in-process wakeup of one account's importer: any number of pulls between two imports become one
/// buffered wakeup, so a burst of submissions costs one import pass (backbone 6.6). Waiting for a wakeup is a tracked
/// wait (`TrackedStream`, backbone 3.7).
package final class ImportTrigger: Sendable {
    /// The wakeups the importer consumes.
    package let wakeups: TrackedStream<Void>
    /// Its continuation, buffering at most one wakeup.
    private let continuation: TrackedStream<Void>.Continuation

    /// A trigger with no wakeup pending.
    package init() {
        let pair = TrackedStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        wakeups = pair.stream
        continuation = pair.continuation
    }

    /// Asks the importer to run; harmless when no importer listens.
    package func pull() {
        continuation.yield(())
    }

    /// Ends the wakeup stream.
    deinit {
        continuation.finish()
    }
}

