package import FabricCore

/// The 24 rows of the design corpus (DESIGN.md 5.2, revision 3), in table order.
package enum CorpusRow: Int, Sendable, CaseIterable, Comparable, CustomStringConvertible {
    /// 1: the cast and Fabric's further accounts.
    case cast = 1
    /// 2: the encrypted DM with Alice Chen.
    case aliceDirect
    /// 3: the encrypted DM with Bob Martinez, Bob typing, Noor's last send refused.
    case bobDirect
    /// 4: `#design-review`.
    case designReview
    /// 5: the polls in Design Review.
    case polls
    /// 6: `#glass-experiments`.
    case glassExperiments
    /// 7: "Fabric Community", 60 members.
    case community
    /// 8: the spaces.
    case spaces
    /// 9: the invites.
    case invites
    /// 10: Low Priority, favourites, a user tag and a draft.
    case tags
    /// 11: recent emoji and the image pack.
    case accountData
    /// 12: "Old Project", upgraded.
    case upgrade
    /// 13: "Announcements", read-only.
    case announcements
    /// 14: "Knock Club".
    case knock
    /// 15: undecryptable and late-key messages.
    case undecryptable
    /// 16: the DM with Priya Nair and her identity reset.
    case priyaDirect
    /// 17: held and failed requests.
    case delays
    /// 18: the federation failures.
    case federation
    /// 19: the health tiers.
    case health
    /// 20: the large account.
    case largeAccount
    /// 21: the sign-in variants.
    case signInVariants
    /// 22: held and previewed rooms.
    case heldRooms
    /// 23: calls.
    case calls
    /// 24: a guest account.
    case guest

    /// Rows compare by number.
    package static func < (lhs: CorpusRow, rhs: CorpusRow) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    /// `row 4 designReview`.
    package var description: String { "row \(rawValue) \(name)" }

    /// The row's name in the render keys and findings.
    package var name: String {
        switch self {
        case .cast: "cast"
        case .aliceDirect: "aliceDirect"
        case .bobDirect: "bobDirect"
        case .designReview: "designReview"
        case .polls: "polls"
        case .glassExperiments: "glassExperiments"
        case .community: "community"
        case .spaces: "spaces"
        case .invites: "invites"
        case .tags: "tags"
        case .accountData: "accountData"
        case .upgrade: "upgrade"
        case .announcements: "announcements"
        case .knock: "knock"
        case .undecryptable: "undecryptable"
        case .priyaDirect: "priyaDirect"
        case .delays: "delays"
        case .federation: "federation"
        case .health: "health"
        case .largeAccount: "largeAccount"
        case .signInVariants: "signInVariants"
        case .heldRooms: "heldRooms"
        case .calls: "calls"
        case .guest: "guest"
        }
    }

    /// Whether the row is a state the render makes rather than data the store holds (rows 17 to 19 and 21): the corpus
    /// check installs each answer or fault on the world, sees the window select its state, and withdraws it.
    package var isRenderTimeState: Bool {
        switch self {
        case .delays, .federation, .health, .signInVariants: true
        default: false
        }
    }
}

/// The cast of DESIGN.md 5.2 (principle 19): fictional people on `example.org` and `example.net` only.
package enum CorpusPerson: Sendable, Hashable, CaseIterable {
    /// Noor Haddad, the account Fabric signs in as.
    case noor
    /// Ava Chen.
    case ava
    /// Ben Ortiz.
    case ben
    /// Maya Lindqvist.
    case maya
    /// Priya Nair.
    case priya
    /// Sam Taylor.
    case sam
    /// Mallory Quinn.
    case mallory
    /// Alice Chen.
    case alice
    /// Bob Martinez.
    case bob
    /// Chloé Moreau.
    case chloe
    /// Release Bot.
    case releaseBot
    /// Élodie Laurent, on `example.net`, as `@elodie:example.net`: registration takes only the historical localpart
    /// characters (`a-z`, `0-9`, `._=-/`), so the accent is in her display name only (CR of W14.17).
    case elodie
    /// The second Ava Chen, on `example.net`, for the duplicate-name suffix.
    case avaNet

    /// The people the corpus registers on `example.org` besides Noor, in table order.
    package static let homePeople: [CorpusPerson] = [.ava, .ben, .maya, .priya, .sam, .mallory, .alice, .bob, .chloe, .releaseBot]

    /// The display name.
    package var displayName: String {
        switch self {
        case .noor: "Noor Haddad"
        case .ava, .avaNet: "Ava Chen"
        case .ben: "Ben Ortiz"
        case .maya: "Maya Lindqvist"
        case .priya: "Priya Nair"
        case .sam: "Sam Taylor"
        case .mallory: "Mallory Quinn"
        case .alice: "Alice Chen"
        case .bob: "Bob Martinez"
        case .chloe: "Chloé Moreau"
        case .releaseBot: "Release Bot"
        case .elodie: "Élodie Laurent"
        }
    }

    /// The localpart.
    package var localpart: String {
        switch self {
        case .noor: "noor"
        case .ava, .avaNet: "ava"
        case .ben: "ben"
        case .maya: "maya"
        case .priya: "priya"
        case .sam: "sam"
        case .mallory: "mallory"
        case .alice: "alice"
        case .bob: "bob"
        case .chloe: "chloe"
        case .releaseBot: "release-bot"
        case .elodie: "elodie"
        }
    }

    /// The server the person's account lives on.
    package var server: String {
        switch self {
        case .elodie, .avaNet: "example.net"
        default: "example.org"
        }
    }

    /// The user ID, `@<localpart>:<server>`.
    package var userID: String { "@\(localpart):\(server)" }

    /// The password the corpus registers the person with; Fabric signs in as Noor with it.
    package var password: String { "corpus-\(localpart)-password" }
}

/// The rooms of the corpus, by role.
package enum CorpusRoom: Hashable, Sendable {
    /// Row 2.
    case aliceDirect
    /// Row 3.
    case bobDirect
    /// Row 4.
    case designReview
    /// Row 6.
    case glassExperiments
    /// Row 7.
    case community
    /// Row 8: the space Fabric Design.
    case fabricDesign
    /// Row 8: the space Fabric Team.
    case fabricTeam
    /// Row 8: the subspace Research of Fabric Design.
    case research
    /// Row 8: Research's room `index` (0 to 2 joined, 3 to 6 not joined).
    case researchRoom(Int)
    /// Row 8: small space `index` (1 to 12).
    case smallSpace(Int)
    /// Row 9.
    case bookClub
    /// Row 9.
    case freeCrypto
    /// Row 12, and its successor.
    case oldProject
    /// Row 12's successor.
    case oldProjectSuccessor
    /// Row 13.
    case announcements
    /// Row 14.
    case knockClub
    /// Row 16.
    case priyaDirect
    /// Row 22: public and world-readable, never joined.
    case climbingClub
    /// Row 22: Noor removed by Maya.
    case oldOffice
    /// Row 22: Noor banned.
    case spamHub
    /// Row 22: a room Noor left.
    case leftRoom
    /// Row 24's room that lets guests join.
    case openLounge
    /// Row 10: favourite `index` (0 to 5) in `m.favourite` order; the fourth is a group conversation.
    case favourite(Int)
    /// Row 10: "Release Planning", in Low Priority.
    case releasePlanning
    /// Row 10: room `index` (0 or 1) of the user tag `u.Projects`.
    case project(Int)
    /// Row 19: the server-notices room.
    case serverNotices
    /// Row 19: "Status Feed", where the catch-up lands.
    case statusFeed
    /// Row 17: "Launch Notes", where sends are held and the transport fails.
    case launchNotes
}

/// What Fabric's store must hold after sync for a row to count as seeded (DESIGN.md 5.2:
/// `designCorpusSeedsEveryListedState` fails if any row is missing). Each expectation names data the corpus created on
/// a world; the test side reads Fabric's store for it.
package enum CorpusExpectation: Sendable, Equatable {
    /// The room is joined and summarised under a name containing `name`.
    case room(RoomId, named: String)
    /// The room is a direct chat.
    case direct(RoomId)
    /// The room is end-to-end encrypted.
    case encrypted(RoomId)
    /// The room is not encrypted.
    case unencrypted(RoomId)
    /// The event is in Fabric's store and Fabric decrypted it.
    case decrypted(EventId, in: RoomId)
    /// The event is in Fabric's store.
    case event(EventId, in: RoomId)
    /// `user` is a member of `room` named `name`.
    case member(UserId, named: String, in: RoomId)
    /// Fabric's account is invited to the room.
    case invited(RoomId)
    /// Fabric's account was removed from the room, or left it.
    case left(RoomId)
    /// Fabric's account is banned from the room.
    case banned(RoomId)
    /// The room is a space.
    case space(RoomId)
    /// The room's state holds `type` under `stateKey`.
    case state(RoomId, type: String, stateKey: String)
    /// An outgoing item of Fabric's in the room failed.
    case failedSend(RoomId)
    /// The room's summary names `successor` as the room that replaced it.
    case successor(of: RoomId, is: RoomId)
    /// The event carries `count` reactions in all, Fabric's own among them where it reacted.
    case reactions(on: EventId, count: Int)
    /// The thread of `root` holds `replies` known replies.
    case thread(root: EventId, replies: Int)
    /// The event was edited `times` times.
    case edited(EventId, times: Int)
    /// The world's room directory lists the room (rows 14 and 22: the directory is browsed at render time, never
    /// synced, so this one is read from the world).
    case listedInDirectory(RoomId)
    /// `user`'s member event in `room` carries a photo (row 1).
    case memberPhoto(UserId, in: RoomId)
    /// The room (or space, or invite) has a photo (rows 8 and 9).
    case roomPhoto(RoomId)
    /// The account's `m.recent_emoji` lists `count` emoji (row 11).
    case recentEmoji(count: Int)
    /// The account enabled the pack `stateKey` of `room` for every room through `m.image_pack.rooms` (row 11).
    case packEnabled(RoomId, stateKey: String)
    /// Fabric's account hid the room's alerts (row 7).
    case alertsHidden(RoomId)
    /// The room's summary lists `tag`, with `order` (its number's text) or none (rows 10 and 19).
    case tagged(RoomId, tag: String, order: String?)
    /// The composer's draft store holds a draft of the room's main timeline (row 10); read from the UI store, not the
    /// account's.
    case draft(RoomId)
    /// The account registry holds a signed-in account of `user`, which the runtime owns (row 1); read from the
    /// registry, not a store.
    case account(UserId)
}

/// What a corpus build seeded: the people, the rooms, and per row what Fabric's store must hold.
package struct CorpusManifest: Sendable {
    /// The user IDs, by person.
    package var people: [CorpusPerson: UserId] = [:]
    /// The rooms, by role.
    package var rooms: [CorpusRoom: RoomId] = [:]
    /// Per row, the expectations.
    package var expectations: [CorpusRow: [CorpusExpectation]] = [:]
    /// The media the worlds host, by what it shows, so a render's test names each read it expects by its media ID
    /// rather than counting reads.
    package var media: [CorpusMedia: CorpusMediaID] = [:]
    /// The events that carry the media, by what they show, so a render can open its room around one.
    package var mediaEvents: [CorpusMedia: EventId] = [:]
    /// Per render-time row (17 to 19, 21, 23), the states the window selected while the corpus held each one.
    package var selections: [CorpusRow: [CorpusWindowState]] = [:]

    /// An empty manifest.
    package init() {}

    /// Adds `expectation` to `row`.
    package mutating func expect(_ expectation: CorpusExpectation, for row: CorpusRow) {
        expectations[row, default: []].append(expectation)
    }

    /// Records that the window selected `state` for `row`.
    package mutating func select(_ state: CorpusWindowState, for row: CorpusRow) {
        selections[row, default: []].append(state)
    }

    /// The rows the manifest holds expectations or selected states for.
    package var rows: [CorpusRow] {
        Set(expectations.keys).union(selections.keys).sorted()
    }
}

/// A state the window selects while the corpus holds a render-time state (DESIGN.md 5.2 rows 17 to 19, 21 and 23).
package enum CorpusWindowState: Sendable, Equatable, CustomStringConvertible {
    /// Row 18: the window told the user that a linked room's alias found no room.
    case aliasNotFound
    /// Row 18: the directory form said a join was refused.
    case joinRefused
    /// Row 18: the directory form said a server's directory could not be listed.
    case directoryFailed
    /// Row 17: the window shows Noor's held send as pending.
    case pendingSend
    /// Row 17: Fabric's syncs fail in transport.
    case transportFailed
    /// Row 19: the window holds the pinned server notice.
    case serverNoticeShown
    /// Row 19: the storage banner of a full disk.
    case storageBanner
    /// Row 19: the re-authentication tier of a soft logout.
    case reauthentication

    /// The state's name.
    package var description: String {
        switch self {
        case .aliasNotFound: "aliasNotFound"
        case .joinRefused: "joinRefused"
        case .directoryFailed: "directoryFailed"
        case .pendingSend: "pendingSend"
        case .transportFailed: "transportFailed"
        case .serverNoticeShown: "serverNoticeShown"
        case .storageBanner: "storageBanner"
        case .reauthentication: "reauthentication"
        }
    }
}

/// A file the corpus hosts on a world, by what it shows (DESIGN.md 5.2 rows 1, 2, 4 and 11): what a render's test
/// expects the window to read.
package enum CorpusMedia: Hashable, Sendable {
    /// A photographed person's profile photo (row 1).
    case avatar(CorpusPerson)
    /// Alice's photo from lunch in the DM (row 2).
    case alicePhoto
    /// Design Review's photos (row 4): Maya's three, then Priya's seven, by their order of sending from 0.
    case designReviewPhoto(Int)
    /// Chloé's PDF in Design Review (row 4).
    case designReviewPDF
    /// Bob's audio note in Design Review (row 4).
    case designReviewAudio
    /// Ben's image with its file name in Design Review (row 4).
    case benImage
    /// The sticker Ava sends from the pack (row 11).
    case sentSticker
}

/// The media ID of an `mxc://` URI, `<server>/<id>`: what a media read's path names after `download/` or
/// `thumbnail/`.
package struct CorpusMediaID: Hashable, Sendable, CustomStringConvertible {
    /// `<server>/<id>`.
    package let rawValue: String

    /// The ID of `uri`, `mxc://<server>/<id>`; nil for any other text, so a malformed URI never matches a read.
    package init?(uri: String) {
        let prefix = "mxc://"
        guard uri.hasPrefix(prefix) else {
            return nil
        }
        let parts = uri.dropFirst(prefix.count).split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty else {
            return nil
        }
        rawValue = "\(parts[0])/\(parts[1])"
    }

    /// The ID a media read's path names (`/_matrix/client/v1/media/download/<server>/<id>[/<file name>]`, or
    /// `thumbnail/`); nil for a path that is no download or thumbnail.
    package init?(readPath path: String) {
        let prefix = "/_matrix/client/v1/media/"
        guard path.hasPrefix(prefix) else {
            return nil
        }
        let segments = path.dropFirst(prefix.count).split(separator: "/", omittingEmptySubsequences: false)
        guard segments.count >= 3, ["download", "thumbnail"].contains(segments[0]), !segments[1].isEmpty, !segments[2].isEmpty else {
            return nil
        }
        rawValue = "\(segments[1])/\(segments[2])"
    }

    /// `<server>/<id>`.
    package var description: String { rawValue }
}

/// Why the corpus could not be seeded.
package enum CorpusFailure: Error, Sendable, Equatable {
    /// A world refused a step of the corpus: the step and the answer.
    case world(String)
    /// A peer failed a step: the step and the peer's error.
    case peer(String)
    /// Fabric could not perform an action the corpus needs from it.
    case fabric(String)
    /// A row needs a room another row creates, and that row did not run.
    case missingRoom(String)
    /// The corpus came to rest with these expectations unmet in Fabric's store.
    case unmet(String)
}
