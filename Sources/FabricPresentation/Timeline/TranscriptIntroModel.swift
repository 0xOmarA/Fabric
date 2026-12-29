package import FabricCore
internal import FabricJSON
package import FabricStore
package import FabricSync
package import Foundation
internal import Observation
internal import os

/// What the conversation intro at the top of history shows (DESIGN 3.8.1, C39's intro): the conversation's title,
/// whether it is a one-to-one conversation, and its one statement about encryption.
nonisolated package struct TranscriptIntro: Sendable, Equatable {
    /// The room, whose ID picks the monogram's hue.
    package let room: RoomId
    /// The conversation's title as the list names it.
    package let title: RoomTitle
    /// Whether the conversation is one-to-one, which names the person instead of the room.
    package let direct: Bool
    /// The encryption the intro states.
    package let encryption: IntroEncryption
    /// In a one-to-one conversation, the other person: its one other joined or invited member, else the first other
    /// sender among the rows shown; their ID picks the default avatar's pair as their rows' avatars do (C28).
    package var person: UserId?
    /// The person's picture in the room, which the intro's avatar shows as their rows' avatars do (C28).
    package var personAvatar: MxcUri?
    /// The person's name in the room, as their rows name them: the line under the intro's title, where Slack's DM intro
    /// shows the person's display name (`owner/02`, "The colleague" under "The colleague"); nil while they have none, and
    /// the title, then their user ID, stands alone.
    package var personName: UserText?
    /// Whether a direct conversation has more than one other member joined or invited: a group, whose intro names the
    /// conversation as a room's does, never one person.
    package var group = false
    /// Who may join the room, by its join rule as the sidebar reads it: a room's intro puts the sidebar's hash or padlock
    /// before its name, as Slack's channel foreword does.
    package var access = RoomAccessGlyph.open
    /// Who invited the account, while the conversation is an invitation it has not answered (DESIGN 3.15.2): the intro
    /// then says "Sam Taylor (@sam:example.org) invited you" where a joined conversation says where it begins. Read
    /// through the lookup the sidebar's invitation rows use, so the two always name the same person.
    package var invitation: InviterName?
    /// The pane already names this inviter, including their address, beside the invitation choices.
    package var inviterShownByActions = false
    /// Who created the room and on which day, which a room's intro says before where the room begins, as Slack's channel
    /// foreword does ("You created this channel yesterday."); nil while the store holds no create event, and for a
    /// direct conversation, whose intro says no such thing.
    package var creation: IntroCreation?
    /// Applicable setup steps for a new room. The timeline filters these by day and live permissions before layout.
    package var setup: [IntroSetup] = []
    /// Once the conversation has started, its messages take precedence over setup.
    package var hasMessages = false
    /// The visible height in which to fit the heading and first-day actions.
    package var setupViewportHeight: CGFloat?
    /// The creator sees how many people named by a private group's heading still have an invitation.
    package var pendingGroupInvitations: Int?

    /// Whether the intro is Slack's one-to-one DM intro: a direct conversation with at most one other person.
    package var isOneToOne: Bool {
        direct && !group
    }

    package init(
        room: RoomId, title: RoomTitle, direct: Bool, encryption: IntroEncryption, person: UserId? = nil, personAvatar: MxcUri? = nil,
        personName: UserText? = nil
    ) {
        self.room = room
        self.title = title
        self.direct = direct
        self.encryption = encryption
        self.person = person
        self.personAvatar = personAvatar
        self.personName = personName
    }
}

/// Actions supported by a new room’s foreword. Both need positive permission in the active account and room.
nonisolated package enum IntroSetup: Sendable, Equatable {
    /// Invite people through the room’s Add People form.
    case invite
    /// Set a topic where the room has none.
    case topic

    /// The account's gate is independent of the room's power levels.
    package func available(to account: AccountCapabilities) -> Bool {
        account.availability(of: self == .invite ? .invite : .changeRoomSettings) == .offered
    }

    /// Rechecked at activation, in case power changed after the last frame.
    package func isOffered(to account: AccountCapabilities, in room: RoomCapabilities) -> Bool {
        guard available(to: account) else { return false }
        switch self {
        case .invite: return room.invite(.notAMember) == .allowed
        case .topic:
            guard let type = try? EventType("m.room.topic") else { return false }
            return room.sendState(type, stateKey: "") == .allowed
        }
    }
}

/// Who created a room and on which local day, as its intro says it.
nonisolated package struct IntroCreation: Sendable, Equatable {
    package let creator: UserId
    /// Whether the account created the room: the intro says "You created this room".
    package let isOwn: Bool
    /// The creator's name in the room, as their rows name them; nil while they have none, and their user ID stands in.
    package let name: UserText?
    /// The local day the room was created on.
    package let day: DayStamp

    package init(creator: UserId, isOwn: Bool, name: UserText?, day: DayStamp) {
        self.creator = creator
        self.isOwn = isOwn
        self.name = name
        self.day = day
    }
}

/// The intro's one statement about encryption (owner decision 24): encrypted, not encrypted, or none while unknown.
nonisolated package enum IntroEncryption: Sendable, Equatable {
    /// "Messages here are end-to-end encrypted."
    case encrypted
    /// "Messages here are not encrypted."
    case notEncrypted
    /// No line.
    case unknown

    /// The statement for the room list's encryption display.
    init(_ display: EncryptionDisplay) {
        switch display {
        case .encrypted, .encryptedDowngradeWarning: self = .encrypted
        case .unencrypted: self = .notEncrypted
        case .unknown: self = .unknown
        }
    }
}

/// Whether the intro's facts are known.
nonisolated package enum TranscriptIntroState: Sendable, Equatable {
    /// Not read yet, or the room has no summary.
    case unknown
    /// Read.
    case known(TranscriptIntro)
}

/// The conversation intro's facts, read from the room's summary and members and read again when they change, beside
/// the timeline's rows so the intro row redraws without laying the list out again.
///
/// ```swift
/// let intro = TranscriptIntroModel(room: room, own: me, formatter: context.formatter, reader: context.reader, feed: context.feed)
/// if case .known(let shown) = intro.state { introRow.show(shown) }
/// ```
package final class TranscriptIntroModel: Observable {
    /// Observation bookkeeping.
    private let registrar = ObservationRegistrar()
    /// The model's listener.
    private let tasks: ModelTasks
    /// The feed subscription, owned here so it leaves the feed the moment the model goes.
    private let subscription: ChangeSubscription
    /// A join can be recorded before sync supplies the room's state and summary.
    private static let inputs: Set<InputKind> = [.summary, .roomState, .membership]
    /// The facts shown now.
    private var stored = TranscriptIntroState.unknown
    /// The read the listener repeats.
    private let reading: IntroRead
    /// Whether the listener runs.
    private var listening = ReadStart.whenAsked
    /// Where the last intro read is kept for the next time the room shows, and under which timeline; nil keeps nothing.
    private let warm: (cache: WarmTimelines, key: TimelineKey)?

    /// The intro of `room` for the account `own`, its title in `formatter`'s locale and the day the room was created in
    /// its calendar, read through `reader` and woken by `feed`, from
    /// now or, with `start` `.whenAsked`, from the first `start()`. With `warm`, it starts from the intro last read for
    /// that timeline, so a room shown again draws its intro in its first frame, and keeps each intro it reads there.
    package init(
        room: RoomId, own: UserId, formatter: TimeFormatter, reader: any SnapshotReading, feed: ChangeFeed, start: ReadStart = .atOnce,
        warm: (cache: WarmTimelines, key: TimelineKey)? = nil
    ) {
        tasks = ModelTasks(taskActivity: feed.taskActivity)
        subscription = feed.subscribe(Self.inputs)
        reading = IntroRead(room: room, own: own, formatter: formatter, reader: reader)
        self.warm = warm
        if let warm, let kept = warm.cache.intro(for: warm.key) {
            stored = .known(kept)
        }
        if start == .atOnce {
            self.start()
        }
    }

    /// Starts reading, once: the timeline asks when its first rows show (ES-B3).
    package func start() {
        guard listening == .whenAsked else {
            return
        }
        listening = .atOnce
        let wakeups = subscription.wakeups
        let reading = reading
        tasks.spawn { [weak self] in
            self?.apply(await reading.current())
            for await _ in wakeups {
                guard let changes = self?.subscription.drain() else { return }
                guard changes.contains(where: { ChangeMatch.touches($0.changes, kinds: Self.inputs, room: reading.room) }) else { continue }
                self?.apply(await reading.current())
            }
        }
    }

    package var state: TranscriptIntroState {
        registrar.access(self, keyPath: \.state)
        return stored
    }

    /// Shows `state` when it differs.
    private func apply(_ state: TranscriptIntroState) {
        guard state != stored else {
            return
        }
        registrar.withMutation(of: self, keyPath: \.state) {
            stored = state
        }
        if case .known(let intro) = state, let warm {
            warm.cache.remember(intro, for: warm.key)
        }
    }
}

/// When a model beside the timeline's rows starts reading: at once, or when the timeline asks, once its first rows show,
/// so a cold room's first rows wait for no read but the window's (ES-B3).
package enum ReadStart: Sendable, Equatable {
    case atOnce
    /// At the first `start()`.
    case whenAsked
}

/// Reads the intro's facts in one snapshot, off the main actor.
nonisolated struct IntroRead: Sendable {
    /// Keep setup eligibility cheap across message and summary updates.
    private let power = RoomPowerMemo()
    let room: RoomId
    /// The account, whose members are not the conversation's person.
    let own: UserId
    /// The locale the title is formatted in and the calendar the room's creation day is read in.
    let formatter: TimeFormatter
    /// The store's readers.
    let reader: any SnapshotReading

    /// The current facts; unknown when the store cannot be read now.
    @concurrent func current() async -> TranscriptIntroState {
        do {
            return try await reader.read { snapshot throws(StoreFailure) in
                try read(in: snapshot)
            }.value
        } catch {
            Log.ui.error("the conversation intro could not be read: \(cases: error)")
            return .unknown
        }
    }

    /// Also used inside a prepared timeline's existing snapshot if its first row is the room introduction.
    func read(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> TranscriptIntroState {
        let locale = formatter.locale
        let facts = RoomFacts(account: own)
        guard case .summarised(let summary) = try RoomSummaryRead.summary(of: room, in: snapshot) else {
            // An invitation has no full summary: its intro is drawn from what the invite carries, its name as the
            // sidebar shows it, and encrypted only when its stripped state says so (DESIGN 3.15.2).
            guard let inviter = try facts.invitingPerson(of: room, in: snapshot).map(InviterName.init),
                let name = try RoomSummaryRead.storedDisplayName(of: room, in: snapshot)
            else {
                return .unknown
            }
            let encryption: IntroEncryption = try facts.strippedStateShowsEncryption(of: room, in: snapshot) ? .encrypted : .unknown
            var intro = TranscriptIntro(room: room, title: RoomTitle(name, locale: locale), direct: false, encryption: encryption)
            intro.invitation = inviter
            return .known(intro)
        }
        // Who the conversation is drawn as, by the one rule the sidebar and the header follow (`ConversationFaces`): a
        // conversation marked direct, or one with no name or picture of its own and exactly one other person,
        // joined, invited or left, is that person's, also after they left.
        let face = try ConversationFaces.face(of: room, own: own, summary: summary, in: snapshot)
        let direct = face != .room
        let person = face.person
        var group = false
        if case .group = face {
            group = true
        }
        var title = RoomTitle(summary.displayName, locale: locale)
        var personName: UserText?
        if let person {
            // A one-to-one conversation is titled by its person, as their rows name them, whatever name the room
            // carries (a bridged DM's `m.room.name`).
            switch try RoomSummaryRead.memberName(of: person, in: room, snapshot: snapshot) {
            case .named(let name):
                title = .plain(name)
                personName = name
            case .notNamed:
                title = .plain(UserText(person.rawValue))
            }
        }
        let personAvatar = try person.flatMap { user throws(StoreFailure) in try RoomSummaryRead.memberAvatar(of: user, in: room, snapshot: snapshot) }
        var intro = TranscriptIntro(
            room: room, title: title, direct: direct, encryption: IntroEncryption(summary.encryption), person: person, personAvatar: personAvatar,
            personName: personName)
        intro.group = group
        let joinRule = try facts.joinRule(of: room, in: snapshot)
        intro.access = RoomAccessGlyph(joinRule: joinRule)
        intro.invitation = try facts.invitingPerson(of: room, in: snapshot).map(InviterName.init)
        if !direct, let creation = try facts.creation(of: room, in: snapshot), let day = try? formatter.dayStamp(of: creation.at) {
            let name: UserText? =
                switch try RoomSummaryRead.memberName(of: creation.creator, in: room, snapshot: snapshot) {
                case .named(let name): name
                case .notNamed: nil
                }
            intro.creation = IntroCreation(creator: creation.creator, isOwn: creation.creator == own, name: name, day: day)
            if creation.creator == own, summary.kind == .room, summary.successor == nil {
                if joinRule == .rule("invite"), case .heroes(let people, others: 0) = summary.displayName, people.count > 1,
                    case .interned(let nid) = try snapshot.lookup(room),
                    case .complete? = try snapshot.query(MemberListSQL.roomCoverage, nid.value).first?.completeness
                {
                    let invited = try snapshot.query(MemberListSQL.membershipShare, Parameters(nid.value, Membership.invite.rawValue)).first
                    intro.pendingGroupInvitations = invited.map(Int.init)
                }
                // Read the rules in this same snapshot. A warm introduction must know its full height
                // before the separate live capability query delivers its first value.
                let rules = try facts.capabilities(of: room, in: snapshot, memo: power)
                intro.setup = [IntroSetup.invite, .topic].filter { $0.isOffered(to: .member, in: rules) }
                if intro.setup.contains(.topic), case .content(let view) = try facts.state("m.room.topic", of: room, in: snapshot),
                    (try? view.decode(String.self, at: JSONKey("topic")))?.isEmpty != true
                {
                    intro.setup.removeAll { $0 == .topic }
                }
            }
        }
        return .known(intro)
    }
}
