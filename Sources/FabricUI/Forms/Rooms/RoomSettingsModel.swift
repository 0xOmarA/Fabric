internal import FabricAPI
package import FabricMedia
package import FabricPresentation
package import FabricCore
package import FabricSync
package import Foundation
internal import SwiftUI

/// Who may join a room: the room's rule as `m.room.join_rules` states it (W12.2, R052; the headless `JoinAccessRule`),
/// restricted rooms with their allow list and a rule this build does not offer as written, so the form never shows or
/// saves one rule as another.
nonisolated package enum RoomJoinRule: Sendable, Hashable {
    /// Only invited people.
    case invite
    /// Anyone.
    case publicRoom
    /// Anyone may ask; a member lets them in.
    case knock
    /// Members of these rooms or spaces may join without an invitation.
    case restricted([RoomId])
    /// Members of these rooms or spaces may join; anyone else may ask.
    case knockRestricted([RoomId])
    /// A rule this build does not offer, as written.
    case unrecognised(String)

    /// The form's rule of the headless `rule`.
    package init(_ rule: JoinAccessRule) {
        switch rule {
        case .invite: self = .invite
        case .publicRoom: self = .publicRoom
        case .knock: self = .knock
        case .restricted(let rooms): self = .restricted(rooms)
        case .knockRestricted(let rooms): self = .knockRestricted(rooms)
        case .unrecognised(let text): self = .unrecognised(text)
        }
    }

    /// The headless rule the backend writes.
    package var access: JoinAccessRule {
        switch self {
        case .invite: .invite
        case .publicRoom: .publicRoom
        case .knock: .knock
        case .restricted(let rooms): .restricted(rooms)
        case .knockRestricted(let rooms): .knockRestricted(rooms)
        case .unrecognised(let text): .unrecognised(text)
        }
    }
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
    /// The current portrait address, when the room has one.
    package let avatar: MxcUri?
    /// Whether this account's change turning encryption on failed at the server and still holds the room (DC 9.4): the
    /// Encryption row says "Couldn't turn on encryption." with Try Again and Keep Unencrypted.
    package let encryptionChangeFailed: Bool

    /// Settings of their parts.
    package init(
        name: String, topic: String, joinRule: RoomJoinRule, history: RoomHistory, encrypted: Bool, guests: RoomGuests,
        encryptionChangeFailed: Bool = false, avatar: MxcUri? = nil
    ) {
        self.name = name
        self.topic = topic
        self.joinRule = joinRule
        self.history = history
        self.encrypted = encrypted
        self.guests = guests
        self.encryptionChangeFailed = encryptionChangeFailed
        self.avatar = avatar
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
    /// A new room photo: the image the user chose, uploaded and written as `m.room.avatar` (`sync.setRoomPhoto`).
    case photo(RoomPhotoChoice)
    /// No room photo: `m.room.avatar` without `url`, no upload (DESIGN 3.18's Remove and Use Monogram).
    case removePhoto
    /// Try Again on a change of the room's encryption that failed at the server (DC 9.4): the change is sent again and
    /// the room stays held.
    case retryEncryptionChange
    /// Keep Unencrypted after a change of the room's encryption failed (DC 9.4): the hold is released for what is sent
    /// afterwards; what it held stays not sent.
    case keepUnencrypted

    /// The account action the change needs (ES 1.4.7): a photo is an upload, removing it a state write.
    var action: AccountAction {
        switch self {
        case .photo: .setRoomPhoto
        case .removePhoto: .removeRoomPhoto
        case .name, .topic, .joinRule, .history, .enableEncryption, .guests, .retryEncryptionChange, .keepUnencrypted: .changeRoomSettings
        }
    }
}

/// The image the user chose for a room's photo (DESIGN 3.18, Choose Photo…): a file the backend stages as ciphertext the
/// way the composer stages an attachment (ES 1.5.7) before it queues the photo.
nonisolated package struct RoomPhotoChoice: Sendable, Equatable {
    /// The chosen file, read where it is.
    package let file: URL

    /// The choice of `file`.
    package init(file: URL) {
        self.file = file
    }
}

/// What a save does to the room's photo besides the other settings.
nonisolated package enum RoomPhotoEdit: Sendable, Equatable {
    /// The photo stays.
    case unchanged
    /// The user chose a new photo.
    case choose(RoomPhotoChoice)
    /// The user removed it, or chose the monogram instead.
    case remove
}

/// How one change ended.
nonisolated package enum RoomSettingOutcome: Sendable, Equatable {
    /// The change is made, or queued with the room's other work.
    case applied
    /// It was not made.
    case failed(RoomAdminFailure)
    /// It was refused before anything was staged or queued.
    case refused(RoomSettingRefusal)
}

/// Why a change was refused before anything was staged or queued.
nonisolated package enum RoomSettingRefusal: Sendable, Equatable {
    /// The account may not make it (ES 1.4.7): a guest sets no room photo.
    case needsFullAccount(AccountAction)
    /// The room's rules refuse it (DC 9.7): the account's power is below the event's state level.
    case notPermitted(CapabilityDenial)
    /// The chosen photo could not be staged: unreadable, larger than the server's `m.upload.size`, or not an image.
    case photoNotPrepared(RoomPhotoProblem)
    /// The join rule is not one the room's version has (`rooms/_index.md` feature matrix).
    case joinRuleNotSupported(JoinRuleKind)
    /// The topic is longer than `RoomTopicLimit.maximum` characters; it is refused whole, never cut (ES 1.8.1).
    case topicTooLong(maximum: Int)
}

/// Why a chosen room photo could not be staged.
nonisolated package enum RoomPhotoProblem: Sendable, Equatable {
    /// The preparer refused it (unreadable, too large for the server, staging failed).
    case preparation(MediaPreparationFailure)
    /// The file is not a still or animated image.
    case notAnImage
}

/// Changes a room's settings: the app role submits `SetStateCommand` (DC 12.1).
nonisolated package protocol RoomSettingsEditing: Sendable {
    /// Applies `change` to `room`.
    func apply(_ change: RoomSettingChange, in room: RoomId) async -> RoomSettingOutcome
    /// Whether the room lets the account set its photo, as far as the account's store knows (its power against the
    /// photo's state level); true when it cannot tell, the server staying authoritative.
    func photoAllowed(in room: RoomId) async -> Bool
    /// Supplies the account's pictures through the shared portrait binding when a user opens Name and Photo.
    @MainActor func roomPhotoSource() -> (any RoomAvatarImages)?
}

nonisolated extension RoomSettingsEditing {
    /// Allowed: an editor that does not read the room's rules leaves the server to answer.
    package func photoAllowed(in room: RoomId) async -> Bool {
        true
    }

    /// A gateway without media still shows the correct fallback portrait.
    @MainActor package func roomPhotoSource() -> (any RoomAvatarImages)? { nil }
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
/// with one typed result per change. A save's changes are fixed when it is asked for: settings read while a question is
/// open (another member's change, `update`) show afterwards and are never sent back. A topic longer than
/// `RoomTopicLimit` ends refused without reaching the editor (`m.room.topic.yaml` asks clients to limit entry). Encryption can be switched on, never off, and asks for confirmation first. The
/// room's photo is set or removed in the same save (DESIGN 3.18's Change Name and Photo): a chosen image is staged and
/// uploaded by the backend, a removal is a state write without an upload.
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
    /// The join rules the room's version has, in the order the form lists them (`RoomJoinAccess.offered`): the form
    /// offers only these, and shows a rule in effect that the list lacks as it is.
    package let joinRules: [JoinRuleKind]
    /// The account's server, which an account limit's line names (C-303); empty when it is not known.
    package let server: String
    /// Makes the changes.
    private let editor: any RoomSettingsEditing
    /// What the account may do: a guest changes settings only on a server that lists the state write for it, and is
    /// asked before it keeps guests out (ES 1.4.7).
    private let capabilities: LiveCapabilities
    /// Bounds each change.
    private let runner: AttemptRunner<RoomSettingOutcome>
    /// Reads whether the room lets the account set its photo.
    private let reads = ModelTasks()
    /// Whether the Name and Photo sheet offers Edit over the avatar: the account may set a room photo (ES 1.4.7: a guest
    /// sets none) and the room's power levels, as last read, let it write the photo; offered until read, the server
    /// staying authoritative (second audit S12).
    package private(set) var photoOffered = true
    /// The shared portrait adapter, created only if the photo editor needs it.
    package private(set) lazy var avatarSource = editor.roomPhotoSource()
    /// The settings as last read, with this form's applied changes that no reading has shown yet laid over them.
    private var current: RoomSettings {
        didSet {
            guard current != oldValue else {
                return
            }
            shownRegistrar.withMutation(of: self, keyPath: \.settingsShown) {}
        }
    }
    /// Observation of `settingsShown`, which changes with the state's or alone (a reading while a result or a question
    /// shows).
    private let shownRegistrar = ObservationRegistrar()
    /// The changes still to make.
    private var queue: [RoomSettingChange] = []
    /// The results so far.
    private var results: [RoomSettingResult] = []
    /// The changes this form applied that no reading has shown yet, each with the settings it was applied to: a change
    /// is recorded when the inbox takes it, and the store holds it only once the server's answer is synced, so a reading
    /// taken meanwhile (one that began before the save, or one the sync has not reached) still holds the value before
    /// it. Such a reading keeps the change laid over it; a reading that holds the change, or another value someone else
    /// set, ends it (`laid(over:)`).
    private var unseen: [(change: RoomSettingChange, before: RoomSettings)] = []
    /// The changes of the latest save, fixed when it was asked for and kept while the guest and encryption questions are
    /// open: a reading that arrives meanwhile (another member's change) never turns into a change of this save, and
    /// every save sets them, so a declined question's changes never reach a later save.
    private var pending: [RoomSettingChange] = []

    /// A form for `room` showing `settings` with the join rules of `joinRules` (its version's) offered, for an account of
    /// `capabilities` (a full account's unless said otherwise) on `server`, which an account limit's line names ("your
    /// server" when it is not given).
    package init(
        room: RoomId, settings: RoomSettings, joinRules: [JoinRuleKind], editor: any RoomSettingsEditing,
        capabilities: LiveCapabilities = LiveCapabilities(.member), server: String = "", time: TimeSource
    ) {
        self.room = room
        self.server = server
        self.joinRules = joinRules
        self.editor = editor
        self.capabilities = capabilities
        current = settings
        runner = AttemptRunner(time: time)
        super.init(.editing(settings))
        settles(on: runner)
        settles(on: reads)
        readPhotoOffered()
    }

    /// Reads whether Edit Photo is offered (`photoOffered`).
    private func readPhotoOffered() {
        guard case .offered = capabilities.availability(of: .setRoomPhoto) else {
            photoOffered = false
            return
        }
        let editor = editor
        let room = room
        reads.spawn { [weak self] in
            let allowed = await editor.photoAllowed(in: room)
            self?.photoOffered = allowed
        }
    }

    /// A form for `room` showing `settings` that offers the three rules every form offered before join rules followed
    /// the room's version (invite, public and knock); the window builds its forms with the version's list instead.
    package convenience init(
        room: RoomId, settings: RoomSettings, editor: any RoomSettingsEditing, capabilities: LiveCapabilities = LiveCapabilities(.member),
        server: String = "", time: TimeSource
    ) {
        self.init(
            room: room, settings: settings, joinRules: [.invite, .publicRoom, .knock], editor: editor, capabilities: capabilities, server: server,
            time: time)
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

    /// The settings as last read, with every change this form saved since applied to them until a reading shows it, or
    /// shows another value someone else set: what the Settings tab shows and its edits start from, so a saved name shows
    /// at once and the next edit starts from it. Observable: a reading redraws the tab whatever the form's state.
    package var settingsShown: RoomSettings {
        shownRegistrar.access(self, keyPath: \.settingsShown)
        return current
    }

    /// The rules the form's picker lists for a room whose rule is `current`: the version's rules that need no list of
    /// rooms, `restricted` and `knock_restricted` with `current`'s rooms when it has some (switching between the two
    /// keeps the list), and `current` itself when the version's list lacks it, so it is shown as it is.
    package func pickableJoinRules(current: RoomJoinRule) -> [RoomJoinRule] {
        let rooms = current.access.allowedRooms
        var rules: [RoomJoinRule] = joinRules.compactMap { kind in
            switch kind {
            case .invite: .invite
            case .publicRoom: .publicRoom
            case .knock: .knock
            case .restricted: rooms.isEmpty ? nil : .restricted(rooms)
            case .knockRestricted: rooms.isEmpty ? nil : .knockRestricted(rooms)
            case .unrecognised: nil
            }
        }
        if !rules.contains(current) {
            rules.append(current)
        }
        return rules
    }

    /// The changes that turn `current` into `draft` with `photo`, in a fixed order, the photo last; encryption is never
    /// switched off.
    package static func changes(from current: RoomSettings, to draft: RoomSettings, photo: RoomPhotoEdit = .unchanged) -> [RoomSettingChange] {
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
        switch photo {
        case .unchanged: break
        case .choose(let choice): changes.append(.photo(choice))
        case .remove: changes.append(.removePhoto)
        }
        return changes
    }

    /// Shows the settings the room has now, with this form's changes no reading has shown yet laid over them; the form
    /// moves only while it edits, and the Settings tab redraws in every state (`settingsShown` is observable). With
    /// `changesStuck` (a change of the room's settings is held, or waits behind a message not sent, DESIGN 3.12.3) it shows
    /// the room's settings as the server has them: the unseen changes stay unseen, and show again if they are still unseen
    /// once nothing is stuck.
    package func update(_ settings: RoomSettings, changesStuck: Bool = false) {
        let laid = laid(over: settings)
        current = changesStuck ? settings : laid
        if case .editing = state {
            move(to: .editing(current))
        }
    }

    /// `reading` with the unseen changes still unseen in it laid over it: a change whose field `reading` holds at its
    /// value is seen, one whose field holds another value than before it was overtaken by someone else's change, and
    /// both end; one whose field still holds the value before it stays and is laid over.
    private func laid(over reading: RoomSettings) -> RoomSettings {
        var shown = reading
        unseen = unseen.filter { entry in
            guard reading.applying(entry.change) != reading, reading.agrees(with: entry.before, on: entry.change) else {
                return false
            }
            shown = shown.applying(entry.change)
            return true
        }
        return shown
    }

    /// Saves `draft` and `photo`: the changes they differ by from `settingsShown` now, fixed now, after a confirmation
    /// when a guest keeps guests out and when it switches encryption on. Nothing is changed while the account is not
    /// offered room settings; a photo the account may not set (a guest's, ES 1.4.7) ends refused without reaching the
    /// backend. A sheet saving one section passes `settingsShown` as it is when Save is pressed, with only that section
    /// changed (3.18.1), so a setting another member changed after the sheet opened is kept, never sent back. Whether the
    /// save was taken: not while another save runs or a question is open (second audit S7), so the caller keeps what the
    /// person typed and says so instead of dropping it.
    @discardableResult
    package func save(_ draft: RoomSettings, photo: RoomPhotoEdit = .unchanged) -> Bool {
        guard case .editing = state, changeAvailability == .offered else {
            return false
        }
        pending = Self.changes(from: current, to: draft, photo: photo)
        if pending.contains(.guests(.notAllowed)), case .guest = capabilities.current.tokenAccess {
            move(to: .confirmingGuestsOff(draft))
        } else {
            confirmEncryptionIfNeeded(draft)
        }
        return true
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

    /// Asks about encryption, showing `draft`, when the save switches it on; otherwise starts saving.
    private func confirmEncryptionIfNeeded(_ draft: RoomSettings) {
        if pending.contains(.enableEncryption) {
            move(to: .confirmingEncryption(draft))
        } else {
            begin(pending)
        }
    }

    /// Try Again on the room's change of its encryption that failed at the server (DC 9.4): the change is sent again.
    package func retryEncryptionChange() {
        guard case .editing = state, current.encryptionChangeFailed, changeAvailability == .offered else {
            return
        }
        begin([.retryEncryptionChange])
    }

    /// Keep Unencrypted after the room's change of its encryption failed (DC 9.4): the hold is released for what is sent
    /// afterwards, and what it held stays not sent.
    package func keepUnencrypted() {
        guard case .editing = state, current.encryptionChangeFailed, changeAvailability == .offered else {
            return
        }
        begin([.keepUnencrypted])
    }

    /// The user confirmed switching encryption on: the save's changes as they were fixed when it was asked for.
    package func confirmEncryption() {
        guard case .confirmingEncryption = state else {
            return
        }
        begin(pending)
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
        guard capabilities.availability(of: change.action) == .offered else {
            results.append(RoomSettingResult(change: change, outcome: .refused(.needsFullAccount(change.action))))
            next()
            return
        }
        if case .topic(let topic) = change, case .tooLong = RoomTopicLimit.check(topic) {
            results.append(RoomSettingResult(change: change, outcome: .refused(.topicTooLong(maximum: RoomTopicLimit.maximum))))
            next()
            return
        }
        move(to: .saving(done: results, remaining: queue.count + 1))
        let editor = editor
        let room = room
        runner.start(limit: Self.limit, operation: { await editor.apply(change, in: room) }) { [weak self] end in
            let outcome: RoomSettingOutcome? =
                switch end {
                case .finished(let outcome): outcome
                case .timedOut: nil
                }
            guard let self else {
                return
            }
            if case .applied? = outcome, current.applying(change) != current {
                unseen.append((change, current))
                current = current.applying(change)
            }
            results.append(RoomSettingResult(change: change, outcome: outcome))
            next()
        }
    }
}

extension RoomSettings {
    /// These settings after `change` was applied; a photo change leaves them as they are.
    package func applying(_ change: RoomSettingChange) -> RoomSettings {
        switch change {
        case .name(let name): with(name: name)
        case .topic(let topic): with(topic: topic)
        case .joinRule(let rule): with(joinRule: rule)
        case .history(let history): with(history: history)
        case .enableEncryption: with(encrypted: true)
        case .guests(let guests): with(guests: guests)
        case .photo, .removePhoto: self
        case .retryEncryptionChange, .keepUnencrypted: with(encryptionChangeFailed: false)
        }
    }

    /// Whether these settings and `other` hold the same value in the field `change` sets; a photo change sets none of
    /// them.
    package func agrees(with other: RoomSettings, on change: RoomSettingChange) -> Bool {
        switch change {
        case .name: name == other.name
        case .topic: topic == other.topic
        case .joinRule: joinRule == other.joinRule
        case .history: history == other.history
        case .enableEncryption: encrypted == other.encrypted
        case .guests: guests == other.guests
        case .photo, .removePhoto: true
        case .retryEncryptionChange, .keepUnencrypted: encryptionChangeFailed == other.encryptionChangeFailed
        }
    }
}
