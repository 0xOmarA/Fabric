package import FabricCore
package import FabricE2EE
package import FabricStore
internal import FabricSync
internal import Observation
internal import os

/// What an encrypted conversation says about the trust of the people in it, in the composer's notice row (DESIGN 3.11.8's
/// "Sending paused by trust policy", 3.14.6; `end_to_end_encryption.md` lines 55 to 72):
///
/// - people whose identity changed since the account pinned or verified it, whom the trust policy holds every send back
///   for (C69): the row says so until the person is verified again or the change is accepted by Send Anyway, so a
///   message never goes to a new identity without the user having been told, sent or not;
/// - otherwise, people whose devices Fabric could not get from their server (the audit's A-2): what is sent here may not
///   reach them until their server answers; Fabric keeps asking (`FailingListRetries`) and their devices get the keys
///   then, from the message each was owed (deferred recipients);
/// - otherwise, people with a device they have not cross-signed (the spec's "non-cross-signed" device): the account's
///   sharing policy gives such a device the room's keys only under every device, so otherwise it cannot read what the user sends
///   here, and its messages are hidden behind Show Message. The row says who, and what the user can do: ask them to
///   verify it. When the conversation's sharing choice is every device (`SharingPolicy.allDevices`), such a device gets
///   the keys, and the row says nothing of it; the marks on the person stay.
///
/// - last, people whose server listed some of their devices wrongly (EI 1.14): such a device is none Fabric stores, so it
///   never gets the keys, under any choice, the account's every device included; the row says so, with nothing to do.
///
/// Before all but a changed identity: this Mac itself, while the account publishes an identity that has not signed it
/// (`DeviceTrust.notCrossSigned`). The specification says messages from such a device SHOULD NOT be displayed
/// (`end_to_end_encryption.md` lines 68 to 71), so people whose clients follow it see nothing of what is sent from here
/// until this Mac is verified (the owner's report 9 of 2026-11-22: a colleague could not read a message sent from Fabric).
///
/// Only the people the room's keys go to are read (joined and invited, `RoomFacts.recipients`, or the members known so far
/// while the full list is not loaded), never the account itself
/// (its own devices are Settings' and the health line's). A user who publishes no cross-signing identity is not named:
/// the spec gives no way to tell which of their devices are theirs, and the sharing setting decides whether they get keys.
/// A conversation that is not encrypted says nothing.
nonisolated package struct ConversationTrust: Sendable, Equatable {
    /// The people whose identity changed, those the account had verified first (`HeldSendNames`' order).
    package let changed: [HeldPerson]
    /// The people with devices they have not verified whom the composer's line names, in the room's member order: in a
    /// conversation of up to `smallConversation` people only (the lead's decision of 2026-11-17).
    package let unsigned: [UnsignedDevicesOwner]
    /// Every person here with devices they have not verified, whatever the conversation's size: whom the Members tab's
    /// list of them names, and how many the conversation's encryption page counts.
    package let unverifiedPeople: [UnsignedDevicesOwner]
    /// The people whose devices Fabric could not get from their server (their device list failed), in the room's member
    /// order: what is sent here may not reach them until their server answers.
    package let unreadDevices: [UnreadDevicesOwner]

    /// The people with devices their server listed wrongly (EI 1.14), which never get the room's keys under any choice, in
    /// the room's member order.
    package let wronglyListed: [UnsignedDevicesOwner]

    /// Whether this Mac is not cross-signed by the account's published identity, so clients that hide messages from
    /// unverified devices hide what is sent from here.
    package let thisMacUnverified: Bool

    /// Nothing to say.
    package static let quiet = ConversationTrust(changed: [], unsigned: [])

    /// A statement from its parts.
    package init(
        changed: [HeldPerson], unsigned: [UnsignedDevicesOwner], unreadDevices: [UnreadDevicesOwner] = [], unverifiedPeople: [UnsignedDevicesOwner]? = nil,
        wronglyListed: [UnsignedDevicesOwner] = [], thisMacUnverified: Bool = false
    ) {
        self.changed = changed
        self.unsigned = unsigned
        self.unreadDevices = unreadDevices
        self.unverifiedPeople = unverifiedPeople ?? unsigned
        self.wronglyListed = wronglyListed
        self.thisMacUnverified = thisMacUnverified
    }

    /// Whether the conversation has nothing to say.
    package var isQuiet: Bool {
        changed.isEmpty && unsigned.isEmpty && unreadDevices.isEmpty && wronglyListed.isEmpty && !thisMacUnverified
    }
}

/// A person with devices they have not cross-signed.
nonisolated package struct UnsignedDevicesOwner: Sendable, Equatable {
    /// The person.
    package let user: UserId
    /// Their name in the room.
    package let name: UserText
    /// How many of their listed devices they have not cross-signed: at least one.
    package let devices: Int
    /// Those devices, in device ID order (empty where a caller counted them only): what a dismissal of the composer's
    /// line covers, so it comes back only when a device joins them.
    package let deviceIDs: [DeviceId]
    /// Their names, in `deviceIDs`' order: the name the owner gave each, or its ID where the server shares none.
    package let deviceNames: [String]

    /// An owner from their parts.
    package init(user: UserId, name: UserText, devices: Int, deviceIDs: [DeviceId] = [], deviceNames: [String] = []) {
        self.user = user
        self.name = name
        self.devices = devices
        self.deviceIDs = deviceIDs
        self.deviceNames = deviceNames
    }
}

/// A person whose devices Fabric could not get from their server.
nonisolated package struct UnreadDevicesOwner: Sendable, Equatable {
    /// The person.
    package let user: UserId
    /// Their name in the room.
    package let name: UserText

    /// An owner from their parts.
    package init(user: UserId, name: UserText) {
        self.user = user
        self.name = name
    }
}

/// The conversation's trust statement, read again whenever trust (device lists, cross-signing, pins, verification),
/// membership or the room's state changes, beside the timeline so the composer's row follows it without a relaunch.
///
/// ```swift
/// let trust = ConversationTrustModel(room: room, own: context.own, reader: context.reader, feed: context.feed)
/// surface.showTrust(trust.state)
/// ```
package final class ConversationTrustModel: Observable {
    /// Observation bookkeeping.
    private let registrar = ObservationRegistrar()
    /// The model's listener.
    private let tasks: ModelTasks
    /// The feed subscription, owned here so it leaves the feed the moment the model goes.
    private let subscription: ChangeSubscription
    /// The statement shown now.
    private var stored = ConversationTrust.quiet
    /// The read the listener repeats.
    private let reading: ConversationTrustRead
    /// Whether the listener runs.
    private var listening = ReadStart.whenAsked

    /// The statement of `room` for the account's device `own`, read through `reader` and woken by `feed`, from now or,
    /// with `start` `.whenAsked`, from the first `start()` (the timeline asks once its first rows show, ES-B3).
    package init(room: RoomId, own: OwnDevice, reader: any SnapshotReading, feed: ChangeFeed, start: ReadStart = .atOnce) {
        tasks = ModelTasks(census: feed.census)
        subscription = feed.subscribe([.trust, .membership, .roomState, .summary])
        reading = ConversationTrustRead(room: room, own: own, reader: reader)
        if start == .atOnce {
            self.start()
        }
    }

    /// Starts reading, once.
    package func start() {
        guard listening == .whenAsked else {
            return
        }
        listening = .atOnce
        let reading = reading
        let wakeups = subscription.wakeups
        tasks.spawn { [weak self] in
            self?.apply(await reading.current())
            for await _ in wakeups {
                _ = self?.subscription.drain()
                self?.apply(await reading.current())
            }
        }
    }

    /// Called with each new statement once it is shown (the composer's trust row follows it).
    package var changed: ((ConversationTrust) -> Void)?

    /// The statement.
    package var state: ConversationTrust {
        registrar.access(self, keyPath: \.state)
        return stored
    }

    /// Shows `state` when it differs.
    private func apply(_ state: ConversationTrust) {
        guard state != stored else {
            return
        }
        registrar.withMutation(of: self, keyPath: \.state) {
            stored = state
        }
        changed?(state)
    }
}

/// Reads the statement in one snapshot, off the main actor.
nonisolated package struct ConversationTrustRead: Sendable {
    /// The room.
    let room: RoomId
    /// This device of the account, whose trust graph decides each device's trust.
    let own: OwnDevice
    /// The store's readers.
    let reader: any SnapshotReading

    /// A read of `room` for `own` through `reader`.
    package init(room: RoomId, own: OwnDevice, reader: any SnapshotReading) {
        self.room = room
        self.own = own
        self.reader = reader
    }

    /// The current statement; quiet when the store cannot be read now.
    @concurrent package func current() async -> ConversationTrust {
        let room = room
        let own = own
        do {
            return try await reader.read { snapshot throws(StoreFailure) -> ConversationTrust in
                try Self.statement(of: room, own: own, in: snapshot)
            }.value
        } catch {
            Log.ui.error("the conversation's trust statement could not be read: \(cases: error)")
            return .quiet
        }
    }

    /// The statement of `room` in `snapshot`.
    package static func statement(of room: RoomId, own: OwnDevice, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> ConversationTrust {
        guard case .summarised(let summary) = try RoomSummaryRead.summary(of: room, in: snapshot) else {
            return .quiet
        }
        switch summary.encryption {
        case .encrypted, .encryptedDowngradeWarning: break
        case .unencrypted, .unknown: return .quiet
        }
        // The people the room's keys go to; before the full member list is loaded (it is loaded for the first encrypted
        // send), the joined and invited members known so far: the row only names people, so a partial list can miss
        // someone until it loads, never name someone wrongly.
        let facts = RoomFacts(account: own.user)
        let people: [UserId]
        switch try facts.recipients(of: room, in: snapshot) {
        case .known(let recipients):
            people = recipients.joined + recipients.invited
        case .unknown, .confirmedAbsent, .unavailable:
            people = try facts.members(of: room, in: snapshot).members.filter { $0.membership == .join || $0.membership == .invite }.map(\.user)
        }
        let changed = try HeldSendNames.changed(among: people, account: own.user, in: snapshot).map { held throws(StoreFailure) in
            HeldPerson(user: held.user, name: try Self.name(of: held.user, in: room, snapshot: snapshot), verified: held.verified, master: held.master)
        }
        // With every device in force here, a device its owner has not verified gets the room's keys: nothing to say of it.
        // In a room of more than `smallConversation` people someone nearly always has such a device, and a line in every
        // conversation would warn of nothing (the lead's decision of 2026-11-17): the line names them only in a smaller
        // one, and the Members tab lists them in any (`unverifiedPeople`).
        let small = try Self.size(of: room, people: people, own: own.user, in: snapshot) <= Self.smallConversation
        let everyDevice = try SharingPolicyStore.settings(of: room, in: snapshot).effective == .allDevices
        let trust = TrustReader(device: own)
        let thisMacUnverified = try trust.deviceTrust(of: own.user, device: own.device, in: snapshot) == .notCrossSigned
        var unsigned: [UnsignedDevicesOwner] = []
        var unread: [UnreadDevicesOwner] = []
        var wronglyListed: [UnsignedDevicesOwner] = []
        for user in people where user != own.user {
            if case .interned(let nid) = try snapshot.lookup(user) {
                let wrong = try WrongListingStore.refusedDevices(of: nid, in: snapshot).count
                if wrong > 0 {
                    wronglyListed.append(UnsignedDevicesOwner(user: user, name: try Self.name(of: user, in: room, snapshot: snapshot), devices: wrong))
                }
            }
            if try trust.deviceListFailing(of: user, in: snapshot) {
                unread.append(UnreadDevicesOwner(user: user, name: try Self.name(of: user, in: room, snapshot: snapshot)))
                continue
            }
            guard !everyDevice else {
                continue
            }
            let devices = try trust.unsignedDeviceNames(of: user, in: snapshot).sorted { $0.id.rawValue < $1.id.rawValue }
            if !devices.isEmpty {
                unsigned.append(
                    UnsignedDevicesOwner(
                        user: user, name: try Self.name(of: user, in: room, snapshot: snapshot), devices: devices.count,
                        deviceIDs: devices.map(\.id), deviceNames: devices.map { $0.name ?? $0.id.rawValue }))
            }
        }
        return ConversationTrust(
            changed: changed, unsigned: small ? unsigned : [], unreadDevices: unread, unverifiedPeople: unsigned, wronglyListed: wronglyListed,
            thisMacUnverified: thisMacUnverified)
    }

    /// The most people a conversation holds for the composer's line to speak of devices their owners have not verified.
    package static let smallConversation = 10

    /// How many people `room` holds: its joined and invited members known here, the account included, or the server's
    /// own count when that is larger (the member list may still be partial).
    static func size(of room: RoomId, people: [UserId], own: UserId, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> Int {
        max(Set(people + [own]).count, try RoomPeopleCount.byServer(of: room, in: snapshot) ?? 0)
    }

    /// `user`'s name in `room`, their user ID when they have none.
    static func name(of user: UserId, in room: RoomId, snapshot: borrowing ReadTransaction) throws(StoreFailure) -> UserText {
        switch try RoomSummaryRead.memberName(of: user, in: room, snapshot: snapshot) {
        case .named(let name): name
        case .notNamed: UserText(user.rawValue)
        }
    }
}
