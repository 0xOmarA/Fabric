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
    /// When and by which build each command is written (`InboxStamp`).
    private let stamping: CommandStamping

    /// A submitter for one account in a process of `role`, stamping each command with `stamping`.
    package init(
        inbox: InboxWriter, account: AccountKey, role: ProcessRole, signals: any ProcessSignals,
        localImports: ImportTrigger, stamping: CommandStamping = .untimed
    ) {
        self.inbox = inbox
        self.account = account
        self.role = role
        self.signals = signals
        self.localImports = localImports
        self.stamping = stamping
    }

    /// Durably records a command, then wakes the owner wherever it runs.
    package func submit(_ command: Command) async throws(CommandSubmitFailure) -> CommandReceipt {
        let placement: InboxAppend
        do {
            placement = try await inbox.append(command.inboxCommand(writtenBy: role, stamp: stamping.stamp()))
        } catch {
            Log.intents.error(
                "command \(command.id, privacy: .public) not recorded: \(cases: error)")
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

/// How a submitter stamps the commands it writes (`InboxStamp`, U-A-1): with this build's stamp and the bound's clock
/// (every composition root, from `RuntimeEnvironment`), so the importer knows a command of an older or another build and
/// runs a person's act's wait from its writing.
package struct CommandStamping: Sendable {
    /// The writing build's stamp.
    package let build: [UInt8]
    /// The bound's clock, nil for a writer with none: its commands carry no continuous reading, and their wait runs from
    /// the import, as before inbox version 2.
    package let clock: IntentWallClock?

    /// Stamping with `build` and `clock`.
    package init(build: [UInt8], clock: IntentWallClock?) {
        self.build = build
        self.clock = clock
    }

    /// The build every process without a stamp of its own writes as (tests, tools), the one an importer without a build
    /// of its own takes as its own.
    package static let unbuilt: [UInt8] = []

    /// No build stamp and no clock (tests, tools): a command of this build whose wait runs from its import.
    package static let untimed = CommandStamping(build: unbuilt, clock: nil)

    /// The stamp of a command written now.
    package func stamp() -> InboxStamp {
        guard let reading = clock?.reading() else {
            return InboxStamp(wall: 0, boot: nil, continuous: nil, build: build)
        }
        return InboxStamp(
            wall: reading.wall.milliseconds, boot: reading.machine?.boot,
            continuous: reading.machine.map { BoundMachineTime.milliseconds(of: $0.sinceBoot) }, build: build)
    }
}
