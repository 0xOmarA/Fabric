package import FabricAPI
package import FabricCore
package import FabricPresentation
package import FabricSync
internal import FabricProtocol
internal import Foundation

/// A display hint between creation and the first synced room summary.
nonisolated package struct CreatedConversationHeading {
    package let name: String
    package let publicJoin: Bool
    package let peer: UserId?

    package init(name: String, publicJoin: Bool = false, peer: UserId? = nil) {
        self.name = name
        self.publicJoin = publicJoin
        self.peer = peer
    }
}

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
    /// The email addresses invited (DESIGN 3.17.4): each is looked up at the account's identity server, and one bound
    /// to nobody is invited by address (`invite_3pid`).
    package let emailInvitees: [String]
    /// Whether this is a space.
    package let isSpace: Bool
    /// Who may join besides invited people: the visibility's rule, or the members of a space (`restricted`, R052).
    package let joining: CreationJoining
    /// Where the room is placed: on its own, or as a child of a space (`m.space.child`/`m.space.parent`, R058).
    package let place: CreationPlace
    /// The people created alongside the user as the room's co-creators (`additional_creators`, room version 12 on, owner
    /// decision 3); empty for none.
    package let coCreators: [UserId]
    /// The message sent once the room exists (New Message to several people), if any.
    package let firstMessage: FirstMessage?

    /// A spec of its parts.
    package init(
        name: String, topic: String?, visibility: RoomVisibility, encrypted: Bool, addressLocalPart: String?, invitees: [UserId], isSpace: Bool,
        joining: CreationJoining = .byVisibility, place: CreationPlace = .standalone, coCreators: [UserId] = [], emailInvitees: [String] = [],
        firstMessage: FirstMessage? = nil
    ) {
        self.emailInvitees = emailInvitees
        self.firstMessage = firstMessage
        self.name = name
        self.topic = topic
        self.visibility = visibility
        self.encrypted = encrypted
        self.addressLocalPart = addressLocalPart
        self.invitees = invitees
        self.isSpace = isSpace
        self.joining = joining
        self.place = place
        self.coCreators = coCreators
    }
}

/// Who may join a new room besides the people invited to it.
nonisolated package enum CreationJoining: Sendable, Equatable {
    /// The visibility decides: anyone for a public room, invited people only for a private one.
    case byVisibility
    /// Anyone may ask to join this room.
    case requests
    /// Members of the selected spaces may join, with requests when the chosen rule permits them.
    case spaceMembers([RoomId], mayRequest: Bool)

    /// Opens the room to the members of one space.
    package static func spaceMembers(_ space: RoomId) -> Self {
        .spaceMembers([space], mayRequest: false)
    }
}

/// What New Room may offer beyond a plain room on the account's server (owner decisions 3 and 15): each option needs a
/// room version the server lists, and is not shown when it has none.
nonisolated package struct RoomCreationOffer: Sendable, Equatable {
    /// Nothing beyond a plain room: the server's capabilities have not been read, or list no version with the features.
    package static let plainRoomsOnly = RoomCreationOffer(spaceMembers: .notOffered, coCreators: .notOffered)

    /// Whether a room can be opened to a space's members (`restricted`, version 8 on).
    package let spaceMembers: CreationOption
    /// Whether the default room version can accept requests to join.
    package let requests: CreationOption
    /// Whether its space-members rule can also accept requests to join.
    package let spaceMembersOrRequests: CreationOption
    /// Whether people can be named co-creators (`additional_creators`, version 12 on).
    package let coCreators: CreationOption
    /// Whether email addresses can be invited: an identity server chosen and its terms accepted (DESIGN 3.17.4).
    package let emailInvitees: CreationOption

    /// The creation options the server and room version offer.
    package init(
        spaceMembers: CreationOption, coCreators: CreationOption, emailInvitees: CreationOption = .notOffered,
        requests: CreationOption = .notOffered, spaceMembersOrRequests: CreationOption = .notOffered
    ) {
        self.spaceMembers = spaceMembers
        self.coCreators = coCreators
        self.emailInvitees = emailInvitees
        self.requests = requests
        self.spaceMembersOrRequests = spaceMembersOrRequests
    }

    /// This offer with email addresses offered or not.
    package func invitingByEmail(_ offered: Bool) -> RoomCreationOffer {
        RoomCreationOffer(
            spaceMembers: spaceMembers, coCreators: coCreators, emailInvitees: offered ? .offered : .notOffered,
            requests: requests, spaceMembersOrRequests: spaceMembersOrRequests)
    }

    /// Limits the request-based rules to versions of the client-server API the account has confirmed.
    package func withAdvertisedRules(_ versions: Knowledge<SupportedVersions>) -> RoomCreationOffer {
        guard case .known(let advertised) = versions else {
            return RoomCreationOffer(spaceMembers: .notOffered, coCreators: coCreators, emailInvitees: emailInvitees)
        }
        return RoomCreationOffer(
            spaceMembers: advertised.advertises(atLeast: MatrixVersion(major: 1, minor: 2)) ? spaceMembers : .notOffered,
            coCreators: coCreators, emailInvitees: emailInvitees,
            requests: advertised.advertises(atLeast: MatrixVersion(major: 1, minor: 1)) ? requests : .notOffered,
            spaceMembersOrRequests: advertised.advertises(atLeast: MatrixVersion(major: 1, minor: 3)) ? spaceMembersOrRequests : .notOffered)
    }

    /// What a server creating rooms in `versions` offers.
    package init(_ versions: RoomCreationVersions) {
        self.init(
            spaceMembers: versions.choice(needing: [.restrictedJoinRule]) == .serverDefault ? .offered : .notOffered,
            coCreators: versions.offers([.additionalCreators]) ? .offered : .notOffered,
            requests: versions.choice(needing: [.knocking]) == .serverDefault ? .offered : .notOffered,
            spaceMembersOrRequests: versions.choice(needing: [.knockRestrictedJoinRule]) == .serverDefault ? .offered : .notOffered)
    }
}

/// Whether New Room shows one option.
nonisolated package enum CreationOption: Sendable, Equatable {
    /// The server can create such a room.
    case offered
    /// It cannot; the option is not shown.
    case notOffered
}

/// How creating a room ended.
nonisolated package enum RoomCreationOutcome: Sendable, Equatable {
    /// The room exists, or is queued and has its identity; the app opens it.
    case created(RoomId)
    /// It was not created.
    case failed(RoomAdminFailure)
    /// Nothing was queued, for this reason.
    case refused(RoomCreationRefusal)
}

/// Why a room was not created before anything was queued.
nonisolated package enum RoomCreationRefusal: Sendable, Equatable {
    /// The email addresses could not be looked up or invited (the identity server is off, its terms are not accepted,
    /// or it did not answer).
    case emailInvitationsUnavailable
    /// The server lists no room version with what the room needs (a space-members rule, co-creators).
    case versionNotOffered
    /// The room cannot be placed in the space it is created in (`SpacePlacement`).
    case placement(SpacePlacementRefusal)
    /// The topic is longer than `RoomTopicLimit.maximum` characters.
    case topicTooLong(maximum: Int)
}

/// Creates rooms: the app role submits `CreateRoomCommand` (DC 12.1) and follows it.
nonisolated package protocol RoomCreating: Sendable {
    /// Creates the room of `spec`.
    func create(_ spec: CreateRoomSpec) async -> RoomCreationOutcome
}

/// What is wrong with the create-room form.
nonisolated package enum CreateRoomProblem: Sendable, Equatable {
    /// A public room needs an address.
    case addressMissing
    /// The address has characters an address cannot have.
    case addressInvalid
    /// The address is longer than an alias may be: the whole alias, `#`, the local part, `:` and the server, has at
    /// most 255 bytes (the spec's room alias grammar), so the local part has at most `maximum`.
    case addressTooLong(maximum: Int)
    /// This entry of the invitation list is not a Matrix ID.
    case inviteeInvalid(String)
    /// The topic is longer than `RoomTopicLimit.maximum` characters.
    case topicTooLong(maximum: Int)
    /// The room is opened to a space's members, which the server's room versions cannot do.
    case restrictionNotOffered
    /// The server did not offer the chosen request-based join rule.
    case requestsNotOffered
    /// The selected join rule needs at least one space on its allow list.
    case allowedSpaceMissing
    /// Co-creators are named, which the server's room versions cannot do.
    case coCreatorsNotOffered
    /// This entry of the co-creator list is not a Matrix ID.
    case coCreatorInvalid(String)
    /// The backend refused the room before queueing it.
    case refused(RoomCreationRefusal)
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
    /// What the form may offer beyond a plain room on the account's server: the view shows the space-members choice
    /// and the Co-creator option only when offered (owner decision 3), and a submission that uses one not offered is
    /// refused. The composition sets it again once it read the account's identity server (email invitees).
    package var offer: RoomCreationOffer
    /// The question asked by the window once the fields have been validated.
    package var reviewCreation: ((CreateRoomSpec, @escaping @MainActor (Bool) -> Void) -> Void)?
    /// The space chosen for the creation that was actually submitted.
    package private(set) var submittedPlace: CreationPlace = .standalone

    /// The heading of the confirmed request. The server can name the new room
    /// by ID several seconds before its first state reaches this account.
    package private(set) var submittedHeading: CreatedConversationHeading?
    /// The current review's number, which changes if the form is reset.
    private var reviewNumber = 0
    /// Whether a validated submission is waiting for confirmation.
    private var awaitingReview = false

    /// A form creating rooms through `creator`, offering `offer`.
    package init(creator: any RoomCreating, offer: RoomCreationOffer, time: TimeSource) {
        self.creator = creator
        self.offer = offer
        runner = AttemptRunner(time: time)
        super.init(.editing([], nil))
        settles(on: runner)
    }

    /// A form creating plain rooms through `creator`, as it did before New Room followed the server's room versions.
    package convenience init(creator: any RoomCreating, time: TimeSource) {
        self.init(creator: creator, offer: .plainRoomsOnly, time: time)
    }

    /// The number of tasks still running (tests and diagnostics).
    package var runningTasks: Int {
        runner.runningTasks
    }

    /// How many late results were thrown away as stale (tests and diagnostics).
    package var discardedResults: Int {
        runner.discarded
    }

    /// The spec of the fields of a plain room, or everything that is wrong with them.
    package static func spec(
        name: String, topic: String, visibility: RoomVisibility, encrypted: Bool, address: String, invitees: String, isSpace: Bool
    ) -> Result<CreateRoomSpec, CreateRoomFailure> {
        spec(
            CreateRoomFields(
                name: name, topic: topic, visibility: visibility, encrypted: encrypted, address: address, invitees: invitees, isSpace: isSpace),
            offer: .plainRoomsOnly)
    }

    /// The spec of `fields` on a server offering `offer`, or everything that is wrong with them: a topic over
    /// `RoomTopicLimit` and an option the server does not offer are problems, never cut or dropped silently.
    package static func spec(_ fields: CreateRoomFields, offer: RoomCreationOffer) -> Result<CreateRoomSpec, CreateRoomFailure> {
        let name = fields.name
        let topic = fields.topic
        let visibility = fields.visibility
        let address = fields.address
        let invitees = fields.invitees
        var problems: [CreateRoomProblem] = []
        /* The name may stay empty (DESIGN.md 3.17.2): the room is then named from its members or its address. */
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedAddress = address.trimmingCharacters(in: .whitespaces)
        if let problem = addressProblem(address, visibility: visibility) {
            problems.append(problem)
        }
        var people: [UserId] = []
        var emails: [String] = []
        for entry in PeopleEntries.split(invitees) {
            if let user = try? UserId(entry) {
                people.append(user)
            } else if offer.emailInvitees == .offered, let address = try? ThreePidAddress(email: entry) {
                emails.append(address.address)
            } else {
                problems.append(.inviteeInvalid(entry))
            }
        }
        let trimmedTopic = topic.trimmingCharacters(in: .whitespacesAndNewlines)
        if case .tooLong = RoomTopicLimit.check(trimmedTopic) {
            problems.append(.topicTooLong(maximum: RoomTopicLimit.maximum))
        }
        switch fields.joining {
        case .byVisibility:
            break
        case .requests:
            if offer.requests == .notOffered {
                problems.append(.requestsNotOffered)
            }
        case .spaceMembers(let spaces, let mayRequest):
            if spaces.isEmpty {
                problems.append(.allowedSpaceMissing)
            }
            if mayRequest ? offer.spaceMembersOrRequests == .notOffered : offer.spaceMembers == .notOffered {
                problems.append(mayRequest ? .requestsNotOffered : .restrictionNotOffered)
            }
        }
        var coCreators: [UserId] = []
        for entry in PeopleEntries.split(fields.coCreators) {
            if let user = try? UserId(entry) {
                coCreators.append(user)
            } else {
                problems.append(.coCreatorInvalid(entry))
            }
        }
        if !coCreators.isEmpty, offer.coCreators == .notOffered {
            problems.append(.coCreatorsNotOffered)
        }
        guard problems.isEmpty else {
            return .failure(CreateRoomFailure(problems: problems))
        }
        return .success(
            CreateRoomSpec(
                name: trimmedName, topic: trimmedTopic.isEmpty ? nil : trimmedTopic, visibility: visibility, encrypted: fields.encrypted,
                addressLocalPart: trimmedAddress.isEmpty ? nil : trimmedAddress, invitees: people, isSpace: fields.isSpace, joining: fields.joining,
                place: fields.place, coCreators: coCreators, emailInvitees: emails))
    }

    /// Submits the form of a plain room.
    package func create(
        name: String, topic: String, visibility: RoomVisibility, encrypted: Bool, address: String, invitees: String, isSpace: Bool
    ) {
        create(CreateRoomFields(name: name, topic: topic, visibility: visibility, encrypted: encrypted, address: address, invitees: invitees, isSpace: isSpace))
    }

    /// Submits `fields`.
    package func create(_ fields: CreateRoomFields) {
        guard case .editing = state, !awaitingReview else {
            return
        }
        let spec: CreateRoomSpec
        switch Self.spec(fields, offer: offer) {
        case .failure(let failure):
            move(to: .editing(failure.problems, nil))
            return
        case .success(let made):
            spec = made
        }
        if let reviewCreation {
            reviewNumber += 1
            let review = reviewNumber
            awaitingReview = true
            reviewCreation(spec) { [weak self] approved in
                guard let self, self.awaitingReview, self.reviewNumber == review else { return }
                self.awaitingReview = false
                if approved { self.submit(spec) }
            }
        } else {
            submit(spec)
        }
    }

    /// Starts the confirmed operation, keeping the placement for the sidebar.
    private func submit(_ spec: CreateRoomSpec) {
        guard case .editing = state else { return }
        submittedPlace = spec.place
        submittedHeading = CreatedConversationHeading(
            name: RoomListText.unjoinedName(spec.name, address: spec.addressLocalPart),
            publicJoin: spec.visibility == .publicRoom && spec.joining == .byVisibility)
        move(to: .creating)
        let creator = creator
        // Past the limit the form says the server has not answered and keeps waiting: a late answer still ends it, so a
        // late refusal is said and Back comes back, and a late room opens (C-384).
        runner.start(slowAfter: Self.limit, operation: { await creator.create(spec) }, slow: { [weak self] in self?.move(to: .timedOut) }) {
            [weak self] end in
            switch end {
            case .finished(.created(let room)): self?.move(to: .created(room))
            case .finished(.failed(let failure)): self?.move(to: .editing([], failure))
            case .finished(.refused(let refusal)): self?.move(to: .editing([.refused(refusal)], nil))
            case .timedOut: self?.move(to: .timedOut)
            }
        }
    }

    /// Goes back to the form after a timeout or leaves a form that is creating.
    package func reset() {
        awaitingReview = false
        runner.cancel()
        move(to: .editing([], nil))
    }

    /// What is wrong with `address` (the local part) for a room of `visibility` on `server`: a public room needs one,
    /// none may hold `#`, `:`, spaces or control characters, and the whole alias may have at most 255 bytes; nil when it
    /// will do. New Group or Room's step 2 asks this before Next, with the account's server; the model, which does not
    /// know the server, holds the local part to what an alias with no server could take.
    package static func addressProblem(_ address: String, visibility: RoomVisibility, server: String = "") -> CreateRoomProblem? {
        let trimmed = address.trimmingCharacters(in: .whitespaces)
        let maximum = aliasMaximum - 2 - server.utf8.count
        switch (visibility, trimmed.isEmpty) {
        case (.publicRoom, true): return .addressMissing
        case (_, false) where !isValidAddress(trimmed): return .addressInvalid
        case (_, false) where trimmed.utf8.count > maximum: return .addressTooLong(maximum: maximum)
        case (.publicRoom, false), (.privateRoom, _): return nil
        }
    }

    /// The most bytes a room alias may have, its sigil and server included (the spec's room alias grammar).
    package static let aliasMaximum = 255

    /// Whether `text` can be the local part of an alias: no `#`, `:`, spaces or control characters.
    private static func isValidAddress(_ text: String) -> Bool {
        !text.contains { $0 == "#" || $0 == ":" || $0.isWhitespace || $0.isNewline || $0.asciiValue.map { $0 < 0x20 } == true }
    }
}

/// What the user entered in New Room.
nonisolated package struct CreateRoomFields: Sendable, Equatable {
    /// The name field.
    package let name: String
    /// The topic field.
    package let topic: String
    /// Who can find and join it.
    package let visibility: RoomVisibility
    /// Whether it is encrypted.
    package let encrypted: Bool
    /// The address field (the local part).
    package let address: String
    /// The invitation field: Matrix IDs separated by commas or spaces.
    package let invitees: String
    /// Whether it is a space.
    package let isSpace: Bool
    /// Who may join besides invited people.
    package let joining: CreationJoining
    /// Where it is placed.
    package let place: CreationPlace
    /// The co-creator field: Matrix IDs separated by commas or spaces.
    package let coCreators: String

    /// Fields of their parts.
    package init(
        name: String, topic: String, visibility: RoomVisibility, encrypted: Bool, address: String, invitees: String, isSpace: Bool,
        joining: CreationJoining = .byVisibility, place: CreationPlace = .standalone, coCreators: String = ""
    ) {
        self.name = name
        self.topic = topic
        self.visibility = visibility
        self.encrypted = encrypted
        self.address = address
        self.invitees = invitees
        self.isSpace = isSpace
        self.joining = joining
        self.place = place
        self.coCreators = coCreators
    }
}

/// Everything wrong with a submission.
nonisolated package struct CreateRoomFailure: Error, Sendable, Equatable {
    /// The problems, in the order of the fields.
    package let problems: [CreateRoomProblem]
}
