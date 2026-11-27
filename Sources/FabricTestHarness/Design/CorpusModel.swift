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

/// One part of a corpus row: an item of DESIGN.md 5.2's "Content" column, so the corpus's coverage is checked part by
/// part rather than row by row (a row with one part missing is not covered). Each part belongs to the row whose steps
/// make it, and the corpus records each part it made in the manifest (`CorpusManifest.made(_:)`); the test side says for
/// each whether the shared corpus makes it, a scene of its own does, or another package owes it (`RowPart.coverage`).
package enum RowPart: String, Sendable, CaseIterable, Comparable, CustomStringConvertible {
    /// Row 1: the cast on both worlds with their peers' keys.
    case cast
    /// Row 1: half the people with profile photos.
    case castPhotos
    /// Row 1: `@noor:example.net` and `@noorh:example.org` signed in beside Noor.
    case furtherAccounts
    /// Row 2: the encrypted DM with Alice.
    case aliceDirect
    /// Row 2: Alice verified by SAS through the window's verification sheet.
    case aliceVerifiedBySAS
    /// Row 2: the 20 messages in runs over two days.
    case aliceRuns
    /// Row 2: Alice's photo.
    case alicePhoto
    /// Row 2: Noor's last message read by Alice at 9:41.
    case aliceReadReceipt
    /// Row 3: the encrypted, unverified DM with Bob and his messages.
    case bobDirect
    /// Row 3: Bob typing.
    case bobTyping
    /// Row 3: Noor's last message refused with 403.
    case bobRefusedSend
    /// Row 4: Design Review with its eight members and its conversation (the link and Noor's two-message run in it).
    case designReviewConversation
    /// Row 4: the thread root with four replies, the last one unread.
    case designReviewThread
    /// Row 4: Ben's message with 12 reactions of 5 kinds, Noor's among them.
    case designReviewReactions
    /// Row 4: Noor's message edited twice.
    case designReviewEdits
    /// Row 4: the rich reply to Ava that mentions Noor.
    case designReviewRichReply
    /// Row 4: the mention of Ben.
    case designReviewMention
    /// Row 4: the code block.
    case designReviewCodeBlock
    /// Row 4: the `@room`.
    case designReviewRoomMention
    /// Row 4: the emoji-only message.
    case designReviewEmojiOnly
    /// Row 4: the location.
    case designReviewLocation
    /// Row 4: the two pinned messages.
    case designReviewPins
    /// Row 4: the message from Priya's unverified second device.
    case designReviewSecondDevice
    /// Row 4: the photo stacks within 60 s.
    case designReviewPhotos
    /// Row 4: the PDF.
    case designReviewPDF
    /// Row 4: the audio file.
    case designReviewAudio
    /// Row 4: Ben's image with its file name and Noor's reaction.
    case designReviewBenImage
    /// Row 4: Noor's Undo Send and a removal by Maya.
    case designReviewUndoAndRemoval
    /// Row 5: the open poll with Noor's vote.
    case openPoll
    /// Row 5: the undisclosed poll.
    case undisclosedPoll
    /// Row 5: the ended poll.
    case endedPoll
    /// Row 6: `#glass-experiments`, unencrypted and public, and its messages.
    case glassExperiments
    /// Row 6: the link with its preview.
    case glassPreview
    /// Row 7: "Fabric Community" with its 60 members.
    case community
    /// Row 7: two members leaving and a newcomer's hello.
    case communityChurn
    /// Row 7: Release Bot's notices.
    case releaseBotNotices
    /// Row 7: Noor's alerts hidden.
    case communityAlertsHidden
    /// Row 8: "Fabric Design" with its photo, holding Design Review and Glass Experiments.
    case fabricDesign
    /// Row 8: the subspace "Research", three rooms joined and four not.
    case research
    /// Row 8: "Fabric Team", without a photo.
    case fabricTeam
    /// Row 8: the twelve small spaces.
    case smallSpaces
    /// Row 8: a small space with an unread room and one with a mention.
    case smallSpaceUnreadAndMention
    /// Row 9: Sam's invite to "Book Club".
    case bookClubInvite
    /// Row 9: Mallory's invite to "Free Crypto", with its photo and the link in its topic.
    case freeCryptoInvite
    /// Row 10: "Release Planning" in Low Priority.
    case lowPriority
    /// Row 10: six favourites in `m.favourite` order, one a group.
    case favourites
    /// Row 10: the user tag `u.Projects` on two rooms.
    case userTag
    /// Row 10: the user tag written by Fabric's own action.
    case userTagThroughFabric
    /// Row 10: the saved draft in Fabric Community.
    case communityDraft
    /// Row 11: `m.recent_emoji` with five entries.
    case recentEmoji
    /// Row 11: Design Review's "Team Stickers" pack, enabled for every room.
    case imagePack
    /// Row 11: Ava's sticker from the pack in Design Review (row 4's sticker).
    case packSticker
    /// Row 12: "Old Project" and its successor, linked by the tombstone and the predecessor.
    case upgrade
    /// Row 12: the upgrade made through the world's upgrade route.
    case upgradeRoute
    /// Row 13: "Announcements", read-only by power levels.
    case readOnlyRoom
    /// Row 14: "Knock Club", with the knock join rule, in the directory.
    case knockClub
    /// Row 14: Knock Club's room version, 7, the first that takes knocks.
    case knockRoomVersion
    /// Row 14: Noor's knock through the directory form's Ask to Join, which then says "Request sent".
    case knockRequest
    /// Row 15: the message from a Priya device that never shares its key.
    case undecryptable
    /// Row 15: the message whose key arrives one clock step later.
    case lateKey
    /// Row 16: the encrypted DM with Priya.
    case priyaDirect
    /// Row 16: Priya verified.
    case priyaVerified
    /// Row 16: Priya resetting her identity.
    case priyaIdentityReset
    /// Row 16: Noor's send the trust policy blocks.
    case trustBlockedSend
    /// Row 17: the send held on the world for 2 s of clock.
    case heldSend
    /// Row 17: the upload reported at 40 percent and held.
    case pacedUpload
    /// Row 17: the upload bar and pill reading the 40 percent.
    case uploadProgressDrawn
    /// Row 17: the period in which the transport fails, and the gap it leaves.
    case transportFailure
    /// Row 17: the transport failure's footer line, the server out of reach with the network path up: "Can't reach
    /// example.org · Fabric will keep trying".
    case offlineLine
    /// Row 18: the grey triangle of `#federation-test`, joined and hosted on a server that answers 502.
    case federationRoomTrouble
    /// Row 18: the join of `#remote:example.net` while `example.net` cannot be reached.
    case remoteAliasJoin
    /// Row 18: the join a server ACL refuses.
    case aclJoin
    /// Row 18: `example.net`'s directory failing to connect.
    case remoteDirectory
    /// Row 19: the soft logout.
    case softLogout
    /// Row 19: notifications not authorized.
    case notificationsDenied
    /// Row 19: the full disk.
    case storageFull
    /// Row 19: the pinned server notice.
    case serverNotice
    /// Row 19: "This Mac isn't verified".
    case macNotVerified
    /// Row 19: the catch-up of 3,204 messages.
    case catchUp
    /// Row 19: the health states the window selects from the freshness board.
    case healthFromFreshness
    /// Row 20: 3,000 rooms and 200 spaces.
    case largeAccount
    /// Row 20: the large account built once into the template and cloned.
    case largeAccountTemplate
    /// Row 21: sign-in with a password.
    case passwordSignIn
    /// Row 21: OAuth 2.0 native sign-in through the scripted browser.
    case oauthSignIn
    /// Row 21: single sign-on with the providers' pictures.
    case singleSignOn
    /// Row 21: registration with a token.
    case tokenRegistration
    /// Row 21: a guest.
    case guestSignIn
    /// Row 22: "Climbing Club", public and world-readable, never joined.
    case climbingClub
    /// Row 22: "Old Office", from which Maya removed Noor.
    case oldOffice
    /// Row 22: "Spam Hub", where Noor is banned.
    case spamHub
    /// Row 22: a room Noor left.
    case leftRoom
    /// Row 23: a one-to-one call with Alice in progress.
    case aliceCall
    /// Row 23: Ben calling.
    case benCalling
    /// Row 24: the guest on `example.org` in a room that allows guests.
    case guestRoom

    /// The row whose steps make the part.
    package var row: CorpusRow {
        switch self {
        case .cast, .castPhotos, .furtherAccounts: .cast
        case .aliceDirect, .aliceVerifiedBySAS, .aliceRuns, .alicePhoto, .aliceReadReceipt: .aliceDirect
        case .bobDirect, .bobTyping, .bobRefusedSend: .bobDirect
        case .designReviewConversation, .designReviewThread, .designReviewReactions, .designReviewEdits, .designReviewRichReply, .designReviewMention,
            .designReviewCodeBlock, .designReviewRoomMention, .designReviewEmojiOnly, .designReviewLocation, .designReviewPins, .designReviewSecondDevice,
            .designReviewPhotos, .designReviewPDF, .designReviewAudio, .designReviewBenImage, .designReviewUndoAndRemoval:
            .designReview
        case .openPoll, .undisclosedPoll, .endedPoll: .polls
        case .glassExperiments, .glassPreview: .glassExperiments
        case .community, .communityChurn, .releaseBotNotices, .communityAlertsHidden: .community
        case .fabricDesign, .research, .fabricTeam, .smallSpaces, .smallSpaceUnreadAndMention: .spaces
        case .bookClubInvite, .freeCryptoInvite: .invites
        case .lowPriority, .favourites, .userTag, .userTagThroughFabric, .communityDraft: .tags
        case .recentEmoji, .imagePack, .packSticker: .accountData
        case .upgrade, .upgradeRoute: .upgrade
        case .readOnlyRoom: .announcements
        case .knockClub, .knockRoomVersion, .knockRequest: .knock
        case .undecryptable, .lateKey: .undecryptable
        case .priyaDirect, .priyaVerified, .priyaIdentityReset, .trustBlockedSend: .priyaDirect
        case .heldSend, .pacedUpload, .uploadProgressDrawn, .transportFailure, .offlineLine: .delays
        case .federationRoomTrouble, .remoteAliasJoin, .aclJoin, .remoteDirectory: .federation
        case .softLogout, .notificationsDenied, .storageFull, .serverNotice, .macNotVerified, .catchUp, .healthFromFreshness: .health
        case .largeAccount, .largeAccountTemplate: .largeAccount
        case .passwordSignIn, .oauthSignIn, .singleSignOn, .tokenRegistration, .guestSignIn: .signInVariants
        case .climbingClub, .oldOffice, .spamHub, .leftRoom: .heldRooms
        case .aliceCall, .benCalling: .calls
        case .guestRoom: .guest
        }
    }

    /// Parts compare in table order.
    package static func < (lhs: RowPart, rhs: RowPart) -> Bool {
        (allCases.firstIndex(of: lhs) ?? 0) < (allCases.firstIndex(of: rhs) ?? 0)
    }

    /// `row 4 designReview: designReviewPins`.
    package var description: String { "\(row): \(rawValue)" }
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
    /// Row 8: the room of small space `index` (1, with an unread message, and 2, with a mention of Noor).
    case smallSpaceRoom(Int)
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
    /// Row 23: the encrypted DM with Ben, where he calls.
    case benDirect
}

/// What Fabric's store must hold after sync for a row to count as seeded (DESIGN.md 5.2: a scene's settle fails at
/// rest while an expectation it seeded is missing). Each expectation names data the corpus created on a world; the test
/// side reads Fabric's store for it.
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
    /// Fabric refuses to display the event because its previously verified sender reset their identity.
    case senderIdentityChanged(EventId, in: RoomId)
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
    /// `user`'s identity, pinned on first sight, changed and the change is not acknowledged.
    case identityChanged(UserId)
    /// `user`'s identity verified by this account: Noor's user-signing key signed their master key (row 2's Alice,
    /// verified by SAS through the window's sheet).
    case identityVerified(UserId)
    /// `user`'s identity, which this account verified, changed and the change is not acknowledged (row 16's Priya,
    /// verified by SAS and then reset).
    case verifiedIdentityChanged(UserId)
    /// An outgoing item of Fabric's in the room is blocked by the trust policy (row 16); read from the account's echoes.
    case blockedSend(RoomId)
    /// Fabric's account publishes a cross-signing identity that has not verified this device (row 19's "This Mac isn't
    /// verified").
    case ownDeviceUnverified
    /// Every one of `rooms` is summarised in Fabric's store, and every one of `spaces` as a space (row 20's large
    /// account, read in one snapshot).
    case summarised(rooms: [RoomId], spaces: [RoomId])
    /// The account's latest typing list of `room` names `user` (row 3's Bob typing); read from the account's ephemeral
    /// maps, not the store.
    case typing(UserId, in: RoomId)
    /// Fabric's store holds the event redacted, its content gone (row 4's Undo Send and Maya's removal).
    case redacted(EventId, in: RoomId)
    /// Fabric's account knocked on the room and waits for an answer (row 14).
    case knocked(RoomId)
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
    /// The parts the corpus made, each recorded by the step that made it.
    package private(set) var parts: Set<RowPart> = []

    /// An empty manifest.
    package init() {}

    /// Records that the corpus made `part`.
    package mutating func made(_ part: RowPart) {
        parts.insert(part)
    }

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
    /// Row 17: Noor's upload is held at 40 percent, which the process's transfer board reports, and its row is pending.
    case uploadHeld
    /// Row 17: Fabric's syncs fail in transport.
    case transportFailed
    /// Row 19: the window holds the pinned server notice.
    case serverNoticeShown
    /// Row 19: the storage banner of a full disk.
    case storageBanner
    /// Row 19: the re-authentication tier of a soft logout.
    case reauthentication
    /// Row 23: Noor's call with Alice is connected in the window's call registry.
    case callConnected
    /// Row 23: Ben's call rings in the window's call registry.
    case callRinging

    /// The state's name.
    package var description: String {
        switch self {
        case .aliasNotFound: "aliasNotFound"
        case .joinRefused: "joinRefused"
        case .directoryFailed: "directoryFailed"
        case .pendingSend: "pendingSend"
        case .uploadHeld: "uploadHeld"
        case .transportFailed: "transportFailed"
        case .serverNoticeShown: "serverNoticeShown"
        case .storageBanner: "storageBanner"
        case .reauthentication: "reauthentication"
        case .callConnected: "callConnected"
        case .callRinging: "callRinging"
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
