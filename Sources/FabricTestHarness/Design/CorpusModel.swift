package import FabricCore

/// The rows of DESIGN.md 5.2's corpus table, each a state of real synced data the renders need.
package enum CorpusRow: Int, Sendable, CaseIterable, Comparable, CustomStringConvertible {
    /// 1: the named people, the 60 members and the second Fabric account.
    case accounts = 1
    /// 2: the verified, encrypted DM with Alice: runs, a photo, Read.
    case aliceDirect
    /// 3: the unverified DM with Bob: typing, a rejected own send.
    case bobDirect
    /// 4: Design Review: replies, a thread, reactions, edits, removals, photos, files, sticker, location, code, mentions.
    case designReview
    /// 5: polls in Design Review.
    case polls
    /// 6: Weekend Climbing: unencrypted, with a link preview.
    case weekendClimbing
    /// 7: Fabric Community: the public room of 60 with churn and bot notices.
    case community
    /// 8: the Fabric Team space, its subspace, rooms and twelve small spaces.
    case spaces
    /// 9: invites to Book Club and Free Crypto.
    case invites
    /// 10: low priority and favourite tags.
    case tags
    /// 11: recent emoji and a user image pack.
    case accountData
    /// 12: Old Project, upgraded.
    case upgrade
    /// 13: Announcements, read-only by power levels.
    case announcements
    /// 14: Knock Club, in the directory.
    case knock
    /// 15: an undecryptable message from a second Priya device.
    case undecryptable
    /// 16: the DM with Priya, verified, then her identity reset; a blocked send.
    case priyaDirect
    /// 17: a delayed send, a throttled upload, the network cut.
    case delays
    /// 18: federation faults.
    case federation
    /// 19: health: soft logout, notifications not authorized, disk full.
    case health
    /// 20: the large account of 3,000 rooms.
    case largeAccount
    /// 21: the sign-in variants.
    case signInVariants

    /// Rows compare by number.
    package static func < (lhs: CorpusRow, rhs: CorpusRow) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    /// `row 4 designReview`.
    package var description: String { "row \(rawValue) \(Self.names[self] ?? "")" }

    /// Each row's name.
    private static let names: [CorpusRow: String] = [
        .accounts: "accounts", .aliceDirect: "aliceDirect", .bobDirect: "bobDirect", .designReview: "designReview", .polls: "polls",
        .weekendClimbing: "weekendClimbing", .community: "community", .spaces: "spaces", .invites: "invites", .tags: "tags",
        .accountData: "accountData", .upgrade: "upgrade", .announcements: "announcements", .knock: "knock", .undecryptable: "undecryptable",
        .priyaDirect: "priyaDirect", .delays: "delays", .federation: "federation", .health: "health", .largeAccount: "largeAccount",
        .signInVariants: "signInVariants",
    ]
}

/// The people of corpus row 1.
package enum CorpusPerson: Sendable, Hashable {
    /// Omar Abdulla, the account Fabric signs in as.
    case me
    /// Alice Chen.
    case alice
    /// Bob Martinez.
    case bob
    /// Priya Nair.
    case priya
    /// Sam Taylor.
    case sam
    /// Mallory Quinn.
    case mallory
    /// Release Bot.
    case releaseBot
    /// The second Fabric account, "Omar (Work)".
    case work
    /// One of the 60 members `m01` to `m60`.
    case member(Int)

    /// The named people, in table order.
    package static let named: [CorpusPerson] = [.alice, .bob, .priya, .sam, .mallory, .releaseBot]

    /// The 60 members.
    package static let members: [CorpusPerson] = (1...60).map(CorpusPerson.member)

    /// The display name.
    package var displayName: String {
        switch self {
        case .me: "Omar Abdulla"
        case .alice: "Alice Chen"
        case .bob: "Bob Martinez"
        case .priya: "Priya Nair"
        case .sam: "Sam Taylor"
        case .mallory: "Mallory Quinn"
        case .releaseBot: "Release Bot"
        case .work: "Omar (Work)"
        case .member(let number): "Member \(number < 10 ? "0" : "")\(number)"
        }
    }

    /// The localpart the corpus registers, before the run's suffix.
    package var localpart: String {
        switch self {
        case .me: "me"
        case .alice: "alice"
        case .bob: "bob"
        case .priya: "priya"
        case .sam: "sam"
        case .mallory: "mallory"
        case .releaseBot: "release-bot"
        case .work: "omar-work"
        case .member(let number): "m\(number < 10 ? "0" : "")\(number)"
        }
    }
}

/// The rooms of the corpus, by role.
package enum CorpusRoom: Hashable, Sendable {
    /// Row 2.
    case aliceDirect
    /// Row 3.
    case bobDirect
    /// Rows 4, 5 and 15.
    case designReview
    /// Row 6.
    case weekendClimbing
    /// Row 7.
    case community
    /// Row 8: the space.
    case fabricTeam
    /// Row 8: the subspace.
    case designSpace
    /// Row 8: a joined room of the space, by number.
    case spaceRoom(Int)
    /// Row 8: the room of the space not joined.
    case notJoined
    /// Row 8: one of the twelve small spaces.
    case smallSpace(Int)
    /// Row 9.
    case bookClub
    /// Row 9.
    case freeCrypto
    /// Row 10.
    case releasePlanning
    /// Row 10: a further favourite DM, by number.
    case favourite(Int)
    /// Row 12: the upgraded room.
    case oldProject
    /// Row 12: its replacement.
    case oldProjectSuccessor
    /// Row 13.
    case announcements
    /// Row 14.
    case knockClub
    /// Row 16.
    case priyaDirect
}

/// What Fabric's store must hold after sync for a row to count as seeded (DESIGN.md 5.2:
/// `designCorpusSeedsEveryListedState` fails if any row is missing). Each expectation names data the corpus created
/// on the server; the test side reads Fabric's store for it.
package enum CorpusExpectation: Sendable, Equatable {
    /// The room is joined and summarised under a name containing `name`.
    case room(RoomId, named: String)
    /// The room is a direct chat.
    case direct(RoomId)
    /// The room is end-to-end encrypted.
    case encrypted(RoomId)
    /// The room is not encrypted.
    case unencrypted(RoomId)
    /// The event is in Fabric's store.
    case event(EventId, in: RoomId)
    /// The event is in Fabric's store and Fabric decrypted it.
    case decrypted(EventId, in: RoomId)
    /// The event stays undecryptable (its key never reached Fabric's device).
    case undecryptable(EventId, in: RoomId)
    /// `user` is a member of `room` named `name`.
    case member(UserId, named: String, in: RoomId)
    /// The room has at least `count` joined members.
    case members(RoomId, atLeast: Int)
    /// `event` carries at least `count` reactions in Fabric's relation index.
    case reactions(on: EventId, atLeast: Int, in: RoomId)
    /// `root` has a thread of at least `count` replies.
    case thread(root: EventId, replies: Int, in: RoomId)
    /// `event` was replaced (edited).
    case edited(EventId, in: RoomId)
    /// `event` was redacted.
    case redacted(EventId, in: RoomId)
    /// The account is invited to the room.
    case invited(RoomId)
    /// The space lists `child`.
    case spaceChild(space: RoomId, child: RoomId)
    /// The room carries the tag.
    case tagged(RoomId, tag: String)
    /// The account data of `type` is in Fabric's store.
    case accountData(type: String)
    /// The room's tombstone names `successor`.
    case successor(of: RoomId, is: RoomId)
    /// The account cannot send messages in the room (power levels).
    case readOnly(RoomId)
    /// `user` read `event` (a read receipt in Fabric's store).
    case readBy(UserId, event: EventId, in: RoomId)
    /// A send of Fabric's into the room failed for good (Not Delivered).
    case failedSend(RoomId)
    /// The server lists the room in its public directory (the directory is browsed at render time, never synced, so
    /// the harness asks the server: a weaker oracle).
    case listedInDirectory(RoomId)
    /// Fabric's registry holds an account of `user` beside the first.
    case secondAccount(UserId)
    /// Fabric trusts `user`'s identity (verified).
    case verified(UserId)
    /// `user`'s identity changed after Fabric verified it (the stronger warning).
    case verifiedThenChanged(UserId)
    /// The scene can produce the state at render time (a fault the proxy injects, a health fact, a sign-in variant),
    /// checked by producing and withdrawing it once.
    case producible(CorpusScenario)
}

/// A state the scene produces at render time rather than seeding into the store (rows 17 to 19 and 21).
package enum CorpusScenario: String, Sendable, Equatable, CaseIterable {
    /// A send delayed 5 s.
    case delayedSend = "delayed-send"
    /// An upload throttled.
    case throttledUpload = "throttled-upload"
    /// The network cut.
    case offline
    /// A join of a remote alias answered 502.
    case remoteJoin502 = "remote-join-502"
    /// A join refused by an ACL.
    case aclRefusal = "acl-refusal"
    /// A remote directory answered 502.
    case remoteDirectory502 = "remote-directory-502"
    /// A soft logout.
    case softLogout = "soft-logout"
    /// Notifications not authorized.
    case notificationsDenied = "notifications-denied"
    /// The disk full.
    case diskFull = "disk-full"
    /// Password sign-in.
    case passwordSignIn = "password-sign-in"
    /// OAuth sign-in.
    case oauthSignIn = "oauth-sign-in"
    /// Single sign-on.
    case singleSignOn = "single-sign-on"
    /// Registration with a token.
    case registration
    /// The large account's list of 3,000 rooms (row 20, its own server and account).
    case largeAccountList = "large-account-list"
}

/// What a corpus run seeded: the people, the rooms, and per row what Fabric's store must hold.
package struct CorpusManifest: Sendable {
    /// The accounts, by person.
    package var people: [CorpusPerson: TestAccount] = [:]
    /// The rooms, by role.
    package var rooms: [CorpusRoom: RoomId] = [:]
    /// Per row, the expectations.
    package var expectations: [CorpusRow: [CorpusExpectation]] = [:]

    /// An empty manifest.
    package init() {}

    /// Adds `expectation` to `row`.
    package mutating func expect(_ expectation: CorpusExpectation, for row: CorpusRow) {
        expectations[row, default: []].append(expectation)
    }

    /// The rows the manifest holds expectations for.
    package var rows: [CorpusRow] {
        expectations.keys.sorted()
    }
}

/// Why the corpus could not be seeded.
package enum CorpusFailure: Error, Sendable, Equatable {
    /// A harness operation failed.
    case harness(HarnessFailure)
    /// A peer answered without the field the corpus needed.
    case unexpectedAnswer(String)
    /// Fabric could not perform an action the corpus needs from it.
    case fabric(String)
    /// A row needs a room another row creates, and that row did not run.
    case missingRoom(String)
}
