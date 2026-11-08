internal import FabricCore
internal import FabricPresentation
package import FabricStore
internal import FabricSync
package import FabricWork
internal import os

/// Settings › Accounts' "Show when I'm online" (`presence.md`, DC 12.1 `sync.presence`; R095, DESIGN 3.24.2): the
/// backend W14.9's checkbox binds, without views, offered to members and guests alike (a guest's choice rides on
/// `/sync` as `set_presence`, ES 1.4.7).
///
/// The choice is the account's `presence_outbox` row (`PresenceOutbox.chosen`, `online` until the user chooses), read
/// when the setting starts following and again at every commit of the account's feed, so a choice made on this Mac's
/// other windows or recorded after a relaunch shows as stored. Turning it off submits `sync.setPresence` with
/// `offline` through the account's inbox, which the owner imports: the app's `/sync` requests send
/// `set_presence=offline` from then on, and a full account also publishes it; turning it on submits `online`. The
/// status message is left as it is.
///
/// A saved status message rides on the same command, so it carries the presence the user chose last: the choice this
/// setting made when the store does not hold it yet (the owner imports commands later), the stored one otherwise. The
/// setting's commands reach the inbox one at a time, in the order the user made them, so the last command always
/// carries the user's last choice and a status saved while the checkbox is turned off never turns presence back on.
///
/// ```swift
/// let presence = settings.presence
/// presence.startFollowing()
/// _ = await presence.setShowOnline(false)
/// ```
package final class PresenceSetting {
    /// Called after `showOnline` changed (the checkbox redraws).
    package var changed: () -> Void = {}
    /// The account's store.
    private let readers: ReaderPool
    /// The account's feed, whose commits read the choice again.
    private let feed: ChangeFeed
    /// The account's inbox.
    private let commands: any CommandSubmitter
    /// The follower, counted in the account feed's census (backbone 6.4).
    private let tasks: ModelTasks
    /// The choice as last read, or as the user just made it.
    package private(set) var showOnline = OnlineVisibility.notRead
    /// The status message as last read, or as the user just set it; nil until read.
    package private(set) var statusMessage: String?
    /// The message the user set that the store does not hold yet.
    private var pendingStatus: String?
    /// The user's choice the store does not hold yet, set when the user makes it, before its command is submitted: a
    /// status saved meanwhile carries it, and reads that still show the earlier choice are not shown, so the checkbox
    /// does not flip back while the owner imports the command.
    private var pending: OnlineVisibility?
    /// How many choices the user made, so a choice whose command failed gives way to the one before it only when no
    /// later choice was made.
    private var choices = 0
    /// Whether one of the setting's commands is being submitted.
    private var submitting = false
    /// The submissions waiting for the one being submitted, oldest first.
    private var turns: [TrackedResumer<Void, Never>] = []
    /// Counts for tests and diagnostics.
    package private(set) var statistics = PresenceSettingStatistics()

    /// The setting of the account whose store `readers` and `feed` reach, submitting through `commands`.
    package init(readers: ReaderPool, feed: ChangeFeed, commands: any CommandSubmitter) {
        self.readers = readers
        self.feed = feed
        self.commands = commands
        tasks = ModelTasks(census: feed.census)
    }

    /// Reads the stored choice now and after every commit of the account's feed. It subscribes before the first read,
    /// so a choice committed in between wakes it.
    package func startFollowing() {
        let subscription = feed.subscribeToEveryCommit()
        tasks.spawn { [weak self] in
            await self?.read()
            for await _ in subscription.wakeups {
                _ = subscription.drain()
                await self?.read()
            }
        }
    }

    /// Records the user's choice: shown online (`online`) or offline (`offline`). The choice holds from now on, for a
    /// status saved before its command is recorded too; one that could not be recorded gives way to the choice before.
    package func setShowOnline(_ show: Bool) async -> PresenceChoiceOutcome {
        let choice: OnlineVisibility = show ? .shown : .hidden
        let before = pending
        choices += 1
        let made = choices
        pending = choice
        await takeTurn()
        defer { endTurn() }
        do throws(CommandSubmitFailure) {
            _ = try await commands.submit(try Self.command(SetPresenceCommand(presence: Self.presence(of: choice))))
        } catch {
            Log.ui.error("the presence choice could not be recorded: \(String(describing: error), privacy: .public)")
            if choices == made {
                pending = before
            }
            return .notRecorded(error)
        }
        apply(choice)
        return .recorded
    }

    /// Records the user's status message (`status_msg`, 3.24.2's Status field), keeping the presence the user chose
    /// (`chosenPresence()`), after the setting's earlier commands; an empty message clears it.
    package func setStatus(_ text: String) async -> PresenceChoiceOutcome {
        let status: PresenceStatusChoice
        if text.isEmpty {
            status = .cleared
        } else {
            do throws(PresenceStatusTextError) {
                status = .message(try PresenceStatusText(text))
            } catch {
                return .invalidStatus
            }
        }
        await takeTurn()
        defer { endTurn() }
        do throws(CommandSubmitFailure) {
            let presence = try await chosenPresence()
            _ = try await commands.submit(try Self.command(SetPresenceCommand(presence: presence, status: status)))
        } catch {
            Log.ui.error("the status message could not be recorded: \(String(describing: error), privacy: .public)")
            return .notRecorded(error)
        }
        pendingStatus = text
        applyStatus(text)
        return .recorded
    }

    /// The presence the user chose last: the setting's choice while the store does not hold it, the stored one
    /// otherwise. The store alone would answer the choice before one whose command the owner has not imported yet.
    private func chosenPresence() async throws(CommandSubmitFailure) -> OwnPresence {
        if let pending {
            return Self.presence(of: pending)
        }
        let stored: OwnPresence
        do throws(StoreFailure) {
            stored = try await readers.read { snapshot throws(StoreFailure) in try PresenceOutbox.chosen(in: snapshot) }.value
        } catch {
            throw .storage(error)
        }
        return pending.map(Self.presence(of:)) ?? stored
    }

    /// Waits until none of the setting's earlier commands is being submitted, then takes the turn: the commands reach
    /// the inbox in the order the user made them.
    private func takeTurn() async {
        guard submitting else {
            submitting = true
            return
        }
        await TrackedContinuation.wait { (turn: TrackedResumer<Void, Never>) in turns.append(turn) }
    }

    /// Hands the turn to the oldest waiting submission, or frees it.
    private func endTurn() {
        guard !turns.isEmpty else {
            submitting = false
            return
        }
        _ = turns.removeFirst().resume(returning: ())
    }

    /// The presence a choice of the checkbox submits.
    private static func presence(of choice: OnlineVisibility) -> OwnPresence {
        choice == .hidden ? .offline : .online
    }

    /// Reads the stored choice.
    private func read() async {
        do {
            let (chosen, message) = try await readers.read { snapshot throws(StoreFailure) in
                (try PresenceOutbox.chosen(in: snapshot), try PresenceOutbox.statusMessage(in: snapshot))
            }.value
            statistics.reads += 1
            if pendingStatus == nil || pendingStatus == message {
                pendingStatus = nil
                applyStatus(message)
            }
            let stored: OnlineVisibility = chosen == .offline ? .hidden : .shown
            if let pending, pending != stored {
                return
            }
            pending = nil
            apply(stored)
        } catch {
            Log.ui.error("the presence choice could not be read: \(String(describing: error), privacy: .public)")
            statistics.reads += 1
            apply(.unreadable)
        }
    }

    /// Shows `message`, telling the field when it changed.
    private func applyStatus(_ message: String) {
        guard message != statusMessage else {
            return
        }
        statusMessage = message
        changed()
    }

    /// Shows `visibility`, telling the checkbox when it changed.
    private func apply(_ visibility: OnlineVisibility) {
        guard visibility != showOnline else {
            return
        }
        showOnline = visibility
        changed()
    }

    /// The command of `payload` from the interface.
    private static func command(_ payload: SetPresenceCommand) throws(CommandSubmitFailure) -> Command {
        do {
            return try Command(payload, lane: .independent, origin: .ui)
        } catch {
            throw .storage(.constraint(ConstraintName(kind: .storeInvariant, detail: "\(SetPresenceCommand.kind) declares invalid payload versions")))
        }
    }
}

/// Whether the user is shown online, as the setting reads it.
package enum OnlineVisibility: Sendable, Equatable {
    /// Not read yet.
    case notRead
    /// Shown online (the stored choice is `online` or `unavailable`, or the user never chose).
    case shown
    /// Shown offline (`offline`).
    case hidden
    /// The account's store could not be read.
    case unreadable
}

/// How recording the user's presence choice ended.
package enum PresenceChoiceOutcome: Sendable, Equatable {
    /// The command is in the account's inbox; the owner imports it.
    case recorded
    /// It could not be recorded; nothing changed.
    case notRecorded(CommandSubmitFailure)
    /// The status message is longer than a status may be; nothing was recorded.
    case invalidStatus
}

/// Counts of one account's presence setting.
package struct PresenceSettingStatistics: Sendable, Equatable {
    /// Reads of the stored choice that ended.
    package var reads = 0
}
