package import FabricCore
internal import Foundation

/// Who can find and join a new room.
nonisolated package enum RoomVisibility: Sendable, Equatable {
    /// Invited people only; the room is not listed.
    case privateRoom
    /// Anyone can find it in the directory and join; it needs an address.
    case publicRoom
}

/// What the user asked for when creating a room or a space.
nonisolated package struct CreateRoomSpec: Sendable, Equatable {
    /// The name.
    package let name: String
    /// The topic, when given.
    package let topic: String?
    /// Who can find and join it.
    package let visibility: RoomVisibility
    /// Whether messages are end-to-end encrypted from the start (cannot be undone).
    package let encrypted: Bool
    /// The local part of the address of a public room, `#local:server`.
    package let addressLocalPart: String?
    /// The people invited at creation.
    package let invitees: [UserId]
    /// Whether this is a space.
    package let isSpace: Bool

    /// A spec of its parts.
    package init(
        name: String, topic: String?, visibility: RoomVisibility, encrypted: Bool, addressLocalPart: String?, invitees: [UserId], isSpace: Bool
    ) {
        self.name = name
        self.topic = topic
        self.visibility = visibility
        self.encrypted = encrypted
        self.addressLocalPart = addressLocalPart
        self.invitees = invitees
        self.isSpace = isSpace
    }
}

/// How creating a room ended.
nonisolated package enum RoomCreationOutcome: Sendable, Equatable {
    /// The room exists, or is queued and has its identity; the app opens it.
    case created(RoomId)
    /// It was not created.
    case failed(RoomAdminFailure)
}

/// Creates rooms: the app role submits `CreateRoomCommand` (DC 12.1) and follows it.
nonisolated package protocol RoomCreating: Sendable {
    /// Creates the room of `spec`.
    func create(_ spec: CreateRoomSpec) async -> RoomCreationOutcome
}

/// What is wrong with the create-room form.
nonisolated package enum CreateRoomProblem: Sendable, Equatable {
    /// A room needs a name.
    case nameEmpty
    /// A public room needs an address.
    case addressMissing
    /// The address has characters an address cannot have.
    case addressInvalid
    /// This entry of the invitation list is not a Matrix ID.
    case inviteeInvalid(String)
}

/// Where the create-room form stands.
nonisolated package enum CreateRoomState: Sendable, Equatable {
    /// The form is shown, with what is wrong with the last submission.
    case editing([CreateRoomProblem], RoomAdminFailure?)
    /// The room is being created.
    case creating
    /// The room exists.
    case created(RoomId)
    /// No answer in time; the room may still appear.
    case timedOut
}

/// The model of the create-room form (ES 1.8.1): checks the fields, builds the spec, creates the room and ends in
/// `created`, a typed failure or `timedOut`.
///
/// ```swift
/// model.create(name: "Plans", topic: "", visibility: .privateRoom, encrypted: true, address: "", invitees: "@bob:example.org", isSpace: false)
/// ```
package final class CreateRoomModel: StateModel<CreateRoomState> {
    /// How long creation may take before the form says so.
    package static let limit = Duration.seconds(60)

    /// Creates rooms.
    private let creator: any RoomCreating
    /// Bounds the creation.
    private let runner: AttemptRunner<RoomCreationOutcome>

    /// A form creating rooms through `creator`.
    package init(creator: any RoomCreating, clock: any Clock<Duration> = ContinuousClock()) {
        self.creator = creator
        runner = AttemptRunner(clock: clock)
        super.init(.editing([], nil))
    }

    /// The number of tasks still running (tests and diagnostics).
    package var runningTasks: Int {
        runner.runningTasks
    }

    /// How many late results were thrown away as stale (tests and diagnostics).
    package var discardedResults: Int {
        runner.discarded
    }

    /// The spec of the fields, or everything that is wrong with them.
    package static func spec(
        name: String, topic: String, visibility: RoomVisibility, encrypted: Bool, address: String, invitees: String, isSpace: Bool
    ) -> Result<CreateRoomSpec, CreateRoomFailure> {
        var problems: [CreateRoomProblem] = []
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedName.isEmpty {
            problems.append(.nameEmpty)
        }
        let trimmedAddress = address.trimmingCharacters(in: .whitespaces)
        switch (visibility, trimmedAddress.isEmpty) {
        case (.publicRoom, true): problems.append(.addressMissing)
        case (_, false) where !isValidAddress(trimmedAddress): problems.append(.addressInvalid)
        case (.publicRoom, false), (.privateRoom, _): break
        }
        var people: [UserId] = []
        for entry in invitees.split(whereSeparator: { $0 == "," || $0.isWhitespace }).map(String.init) {
            if let user = try? UserId(entry) {
                people.append(user)
            } else {
                problems.append(.inviteeInvalid(entry))
            }
        }
        guard problems.isEmpty else {
            return .failure(CreateRoomFailure(problems: problems))
        }
        let trimmedTopic = topic.trimmingCharacters(in: .whitespacesAndNewlines)
        return .success(
            CreateRoomSpec(
                name: trimmedName, topic: trimmedTopic.isEmpty ? nil : trimmedTopic, visibility: visibility, encrypted: encrypted,
                addressLocalPart: trimmedAddress.isEmpty ? nil : trimmedAddress, invitees: people, isSpace: isSpace))
    }

    /// Submits the form.
    package func create(
        name: String, topic: String, visibility: RoomVisibility, encrypted: Bool, address: String, invitees: String, isSpace: Bool
    ) {
        guard case .editing = state else {
            return
        }
        let spec: CreateRoomSpec
        switch Self.spec(name: name, topic: topic, visibility: visibility, encrypted: encrypted, address: address, invitees: invitees, isSpace: isSpace) {
        case .failure(let failure):
            move(to: .editing(failure.problems, nil))
            return
        case .success(let made):
            spec = made
        }
        move(to: .creating)
        let creator = creator
        runner.start(limit: Self.limit, operation: { await creator.create(spec) }) { [weak self] end in
            switch end {
            case .finished(.created(let room)): self?.move(to: .created(room))
            case .finished(.failed(let failure)): self?.move(to: .editing([], failure))
            case .timedOut: self?.move(to: .timedOut)
            }
        }
    }

    /// Goes back to the form after a timeout or leaves a form that is creating.
    package func reset() {
        runner.cancel()
        move(to: .editing([], nil))
    }

    /// Whether `text` can be the local part of an alias: no `#`, `:`, spaces or control characters.
    private static func isValidAddress(_ text: String) -> Bool {
        !text.contains { $0 == "#" || $0 == ":" || $0.isWhitespace || $0.isNewline || $0.asciiValue.map { $0 < 0x20 } == true }
    }
}

/// Everything wrong with a submission.
nonisolated package struct CreateRoomFailure: Error, Sendable, Equatable {
    /// The problems, in the order of the fields.
    package let problems: [CreateRoomProblem]
}
