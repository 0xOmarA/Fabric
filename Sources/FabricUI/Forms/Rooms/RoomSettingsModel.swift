internal import FabricAPI
package import FabricPresentation
package import FabricCore
internal import Foundation

/// Who may join a room.
nonisolated package enum RoomJoinRule: Sendable, Equatable {
    /// Only invited people.
    case invite
    /// Anyone.
    case publicRoom
    /// Anyone may ask; a member lets them in.
    case knock
}

/// What new members can read of the room's past.
nonisolated package enum RoomHistory: Sendable, Equatable {
    /// Everything since they were invited.
    case invited
    /// Everything since they joined.
    case joined
    /// Everything since the setting was made, for every member.
    case shared
    /// Anyone, even without joining.
    case worldReadable
}

/// Whether guests may join a room (`guest_access.md`): only `can_join` lets them; a room without the event, or with a
/// value this build does not know, keeps them out.
nonisolated package enum RoomGuests: Sendable, Equatable {
    /// Guests may join (`m.room.guest_access` is `can_join`).
    case allowed
    /// Guests may not join.
    case notAllowed
}

/// The settings of a room the form edits (ES 1.8.1 "room settings").
nonisolated package struct RoomSettings: Sendable, Equatable {
    /// The name.
    package let name: String
    /// The topic.
    package let topic: String
    /// Who may join.
    package let joinRule: RoomJoinRule
    /// What new members can read.
    package let history: RoomHistory
    /// Whether the room is end-to-end encrypted; it can only be switched on.
    package let encrypted: Bool
    /// Whether guests may join.
    package let guests: RoomGuests

    /// Settings of their parts.
    package init(name: String, topic: String, joinRule: RoomJoinRule, history: RoomHistory, encrypted: Bool, guests: RoomGuests) {
        self.name = name
        self.topic = topic
        self.joinRule = joinRule
        self.history = history
        self.encrypted = encrypted
        self.guests = guests
    }
}

/// One change to a room's settings.
nonisolated package enum RoomSettingChange: Sendable, Equatable {
    /// A new name.
    case name(String)
    /// A new topic.
    case topic(String)
    /// A new join rule.
    case joinRule(RoomJoinRule)
    /// A new history visibility.
    case history(RoomHistory)
    /// Switch encryption on, for good.
    case enableEncryption
    /// Let guests join, or keep them out.
    case guests(RoomGuests)
}

/// How one change ended.
nonisolated package enum RoomSettingOutcome: Sendable, Equatable {
    /// The change is made, or queued with the room's other work.
    case applied
    /// It was not made.
    case failed(RoomAdminFailure)
}

/// Changes a room's settings: the app role submits `SetStateCommand` (DC 12.1).
nonisolated package protocol RoomSettingsEditing: Sendable {
    /// Applies `change` to `room`.
    func apply(_ change: RoomSettingChange, in room: RoomId) async -> RoomSettingOutcome
}

/// What happened to one change; `outcome` is `nil` for a change that did not finish in time.
nonisolated package struct RoomSettingResult: Sendable, Equatable {
    /// The change.
    package let change: RoomSettingChange
    /// How it ended.
    package let outcome: RoomSettingOutcome?
}

/// Where the room settings form stands.
nonisolated package enum RoomSettingsState: Sendable, Equatable {
    /// The settings are shown.
    case editing(RoomSettings)
    /// Switching encryption on is irreversible, so the form asks first; the whole draft waits.
    case confirmingEncryption(RoomSettings)
    /// A guest turning the room's guest access off asks first: the server then removes every guest, the guest itself
    /// included (ES 1.4.7, "Stop Allowing Guests?"); the whole draft waits.
    case confirmingGuestsOff(RoomSettings)
    /// The changes are being made one after another.
    case saving(done: [RoomSettingResult], remaining: Int)
    /// Every change has a result.
    case saved([RoomSettingResult])
}

/// The model of the room settings form (ES 1.8.1): changes only what the user changed, one change at a time, and ends
/// with one typed result per change. Encryption can be switched on, never off, and asks for confirmation first.
///
/// Every change is a state write (`PUT /rooms/{roomId}/state`), which `guest_access.md` lists for guests only from
/// v1.2, so the form offers changes only while the account's capabilities offer `changeRoomSettings` (ES 1.4.7,
/// DESIGN 3.18.11): otherwise the settings are read-only and a save changes nothing. The capabilities are read at every
/// save, so a guest whose server facts or upgrade arrive while the form is open gets the change offered at once.
///
/// ```swift
/// model.save(RoomSettings(name: "Plans", topic: "", joinRule: .invite, history: .shared, encrypted: true, guests: .notAllowed))
/// ```
package final class RoomSettingsModel: StateModel<RoomSettingsState> {
    /// How long one change may take before it is reported as unfinished.
    package static let limit = Duration.seconds(30)

    /// The room edited.
    package let room: RoomId
    /// Makes the changes.
    private let editor: any RoomSettingsEditing
    /// What the account may do: a guest changes settings only on a server that lists the state write for it, and is
    /// asked before it keeps guests out (ES 1.4.7).
    private let capabilities: LiveCapabilities
    /// Bounds each change.
    private let runner: AttemptRunner<RoomSettingOutcome>
    /// The settings as last read.
    private var current: RoomSettings
    /// The changes still to make.
    private var queue: [RoomSettingChange] = []
    /// The results so far.
    private var results: [RoomSettingResult] = []

    /// A form for `room` showing `settings`, for an account of `capabilities` (a full account's unless said otherwise).
    package init(
        room: RoomId, settings: RoomSettings, editor: any RoomSettingsEditing, capabilities: LiveCapabilities = LiveCapabilities(.member),
        clock: any Clock<Duration> = ContinuousClock()
    ) {
        self.room = room
        self.editor = editor
        self.capabilities = capabilities
        current = settings
        runner = AttemptRunner(clock: clock)
        super.init(.editing(settings))
    }

    /// Whether the account may change the room's settings now (ES 1.4.7's `changeRoomSettings`): the view shows the
    /// fields and Save when they are offered, the settings read-only otherwise.
    package var changeAvailability: ActionAvailability {
        capabilities.availability(of: .changeRoomSettings)
    }

    /// The number of tasks still running (tests and diagnostics).
    package var runningTasks: Int {
        runner.runningTasks
    }

    /// The changes that turn `current` into `draft`, in a fixed order; encryption is never switched off.
    package static func changes(from current: RoomSettings, to draft: RoomSettings) -> [RoomSettingChange] {
        var changes: [RoomSettingChange] = []
        if draft.name != current.name {
            changes.append(.name(draft.name))
        }
        if draft.topic != current.topic {
            changes.append(.topic(draft.topic))
        }
        if draft.joinRule != current.joinRule {
            changes.append(.joinRule(draft.joinRule))
        }
        if draft.history != current.history {
            changes.append(.history(draft.history))
        }
        if draft.guests != current.guests {
            changes.append(.guests(draft.guests))
        }
        if draft.encrypted && !current.encrypted {
            changes.append(.enableEncryption)
        }
        return changes
    }

    /// Shows the settings the room has now, unless the form is saving.
    package func update(_ settings: RoomSettings) {
        current = settings
        if case .editing = state {
            move(to: .editing(settings))
        }
    }

    /// Saves `draft`: the changes it differs by, after a confirmation when a guest keeps guests out and when it
    /// switches encryption on. Nothing is changed while the account is not offered room settings.
    package func save(_ draft: RoomSettings) {
        guard case .editing = state, changeAvailability == .offered else {
            return
        }
        let changes = Self.changes(from: current, to: draft)
        if changes.contains(.guests(.notAllowed)), case .guest = capabilities.current.tokenAccess {
            move(to: .confirmingGuestsOff(draft))
        } else {
            confirmEncryptionIfNeeded(draft)
        }
    }

    /// The guest confirmed keeping guests out: the encryption question follows when the draft also switches it on.
    package func confirmGuestsOff() {
        guard case .confirmingGuestsOff(let draft) = state else {
            return
        }
        confirmEncryptionIfNeeded(draft)
    }

    /// The guest kept guests allowed: back to the form with the settings as they are.
    package func declineGuestsOff() {
        guard case .confirmingGuestsOff = state else {
            return
        }
        move(to: .editing(current))
    }

    /// Asks about encryption when `draft` switches it on, otherwise starts saving.
    private func confirmEncryptionIfNeeded(_ draft: RoomSettings) {
        let changes = Self.changes(from: current, to: draft)
        if changes.contains(.enableEncryption) {
            move(to: .confirmingEncryption(draft))
        } else {
            begin(changes)
        }
    }

    /// The user confirmed switching encryption on.
    package func confirmEncryption() {
        guard case .confirmingEncryption(let draft) = state else {
            return
        }
        begin(Self.changes(from: current, to: draft))
    }

    /// The user declined: back to the form with the settings as they are.
    package func declineEncryption() {
        guard case .confirmingEncryption = state else {
            return
        }
        move(to: .editing(current))
    }

    /// Closes the result and shows the settings again.
    package func dismiss() {
        guard case .saved = state else {
            return
        }
        move(to: .editing(current))
    }

    /// Starts making `changes`, unless the account stopped being offered room settings while a confirmation was open:
    /// then the form shows the settings as they are and nothing is changed.
    private func begin(_ changes: [RoomSettingChange]) {
        guard changeAvailability == .offered else {
            move(to: .editing(current))
            return
        }
        queue = changes
        results = []
        next()
    }

    /// Makes the next change, or finishes.
    private func next() {
        guard !queue.isEmpty else {
            move(to: .saved(results))
            return
        }
        let change = queue.removeFirst()
        move(to: .saving(done: results, remaining: queue.count + 1))
        let editor = editor
        let room = room
        runner.start(limit: Self.limit, operation: { await editor.apply(change, in: room) }) { [weak self] end in
            let outcome: RoomSettingOutcome? =
                switch end {
                case .finished(let outcome): outcome
                case .timedOut: nil
                }
            self?.results.append(RoomSettingResult(change: change, outcome: outcome))
            self?.next()
        }
    }
}
