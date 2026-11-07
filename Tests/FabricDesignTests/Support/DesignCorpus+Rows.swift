import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricJSON
import FabricStore
import FabricSync
import FabricTestHarness
import FabricTestServer
import FabricWork
import Foundation

/// The corpus rows of DESIGN.md 5.2 beyond the first conversations, each as timed steps the corpus replays in one time
/// order with the conversations (`DesignCorpus.seed`): a row's rooms are made on Monday afternoon, after the first
/// conversations' Monday morning, and its events land where the table puts them. Each step is a production path:
/// the peers' sends, raw requests of the people's own devices, and Fabric's own actions through the shown account.
///
/// What a row cannot make on the in-process worlds yet waits for another package: `DesignCorpus.owedRows`.
extension DesignCorpus {
    /// The parts of rows that wait on a package outside W14.17, each naming its owner; every other part of every row
    /// is built (`builtRows`, `ownSceneRows`). `designCorpusSeedsEveryListedState`'s coverage case reads it.
    static let owedRows: [CorpusRow: [OwedPart]] = [
        .aliceDirect: [.aliceVerifiedBySAS],
        .bobDirect: [.bobTyping],
        .designReview: [.undoSendAndRemoval],
        .tags: [.userTagThroughFabric],
        .upgrade: [.upgradeRoute],
        .knock: [.knockRoomVersionAndKnock],
        .undecryptable: [.lateKey],
        .priyaDirect: [.priyaVerifiedThenReset],
        .delays: [.offlineLine],
        .federation: [.joinedRoomServerTrouble],
        .health: [.macNotVerified, .healthFromFreshness],
        .largeAccount: [.largeAccountTemplate],
    ]

    // MARK: Row 3

    /// Row 3: the encrypted DM with Bob Martinez; three messages on Tuesday; on Wednesday the world refuses every send
    /// into the room with 403, so Noor's last message fails.
    func bobDirectSteps() -> [CorpusStep] {
        let lines = [
            CorpusLine(from: .bob, at: CorpusTime.tuesday(hour: 10, minute: 0), text: "Did you see the new filter menu?"),
            CorpusLine(from: .noor, at: CorpusTime.tuesday(hour: 10, minute: 2), text: "Not yet, can you send me a link?"),
            CorpusLine(from: .bob, at: CorpusTime.tuesday(hour: 10, minute: 4), text: "It is in this morning's build."),
        ]
        let setUp = action(at: CorpusTime.monday(hour: 15, minute: 0)) { corpus in
            let bob = try await corpus.peer(.bob)
            let room = try await bob.createRoom(inviting: [try corpus.user(.noor)], encrypted: true)
            corpus.manifest.rooms[.bobDirect] = room
            try await corpus.setDisplayName(of: .bob, in: room)
            try await corpus.noorAccepts(room)
            try await corpus.markDirect(room, with: .bob)
            corpus.manifest.expect(.encrypted(room), for: .bobDirect)
            corpus.manifest.expect(.direct(room), for: .bobDirect)
            corpus.manifest.expect(.member(try corpus.user(.bob), named: CorpusPerson.bob.displayName, in: room), for: .bobDirect)
        }
        let refused = action(at: CorpusTime.wednesday(hour: 9, minute: 31)) { corpus in
            let room = try corpus.room(.bobDirect)
            for prefix in DesignCorpus.sendPrefixes(of: room) {
                corpus.scene.worlds.org.server.answerAlways(
                    RequestPattern(.put, pathPrefix: prefix),
                    with: .response(.matrixError(status: 403, errcode: "M_FORBIDDEN", message: "You are not allowed to send here.")))
            }
            let send = SendRoomEventCommand(
                room: room, transaction: .generate(), eventType: try EventType("m.room.message"),
                content: ["msgtype": "m.text", "body": "Sounds good, talk soon"], kind: .message, target: .none, thread: .main)
            _ = try await corpus.session.surface.sends.submit(send, origin: .ui)
            corpus.manifest.expect(.failedSend(room), for: .bobDirect)
        }
        return [setUp] + lines.map { line in deferredMessage(line, row: .bobDirect, room: .bobDirect, expectation: .decrypted) } + [refused]
    }

    // MARK: Row 4's relations

    /// Row 4's relations and kinds: a thread root with four replies (Noor's among them, Priya's the unread last one), a
    /// message with 12 reactions of 5 kinds (Noor's through the window's reaction action), Noor's message edited twice
    /// through her send path, a rich reply to Ava that mentions Noor, a mention of Ben, a code block, `@room`, an
    /// emoji-only message, a location, two pinned messages and a message from Priya's second device.
    func designReviewRelationSteps() -> [CorpusStep] {
        let row = CorpusRow.designReview
        var steps: [CorpusStep] = []
        steps.append(peerContent(.ava, at: CorpusTime.tuesday(hour: 11, minute: 10), row: row, key: "thread-root",
            ["msgtype": "m.text", "body": "Thread: which symbols go in the header's actions capsule?"]))
        for (person, minute, text) in [(CorpusPerson.ben, 12, "Find and the pin, nothing else."), (.maya, 14, "Agreed, the call button lives beside them.")] {
            steps.append(threadReply(from: person, at: CorpusTime.tuesday(hour: 11, minute: minute), text: text))
        }
        steps.append(action(at: CorpusTime.tuesday(hour: 11, minute: 16)) { corpus in
            let room = try corpus.room(.designReview)
            let root = try corpus.event("thread-root")
            let reply: JSONObject = [
                "msgtype": "m.text", "body": "Then the overflow menu takes the rest.",
                "m.relates_to": ["rel_type": "m.thread", "event_id": .string(root.rawValue), "is_falling_back": true,
                                 "m.in_reply_to": ["event_id": .string(root.rawValue)]],
            ]
            let event = try await corpus.noorSends(reply, type: "m.room.message", kind: .message, target: .event(root), thread: .thread(root: root), in: room)
            corpus.manifest.expect(.event(event, in: room), for: row)
        })
        steps.append(threadReply(from: .priya, at: CorpusTime.wednesday(hour: 9, minute: 46), text: "Late to this: +1 on the overflow menu."))
        let reactions: [(CorpusPerson, String)] = [
            (.ava, "👍"), (.maya, "👍"), (.priya, "👍"), (.alice, "👍"), (.chloe, "❤️"), (.bob, "❤️"), (.ava, "❤️"), (.maya, "🎉"), (.priya, "🎉"),
            (.alice, "👀"), (.bob, "😂"),
        ]
        for (index, reaction) in reactions.enumerated() {
            steps.append(action(at: CorpusTime.tuesday(hour: 11, minute: 30, second: index * 5)) { corpus in
                let target = try corpus.event("ben-toolbar")
                _ = try await corpus.peerSends(
                    ["m.relates_to": ["rel_type": "m.annotation", "event_id": .string(target.rawValue), "key": .string(reaction.1)]], type: "m.reaction",
                    from: reaction.0, in: try corpus.room(.designReview))
            })
        }
        steps.append(action(at: CorpusTime.tuesday(hour: 11, minute: 32)) { corpus in
            let room = try corpus.room(.designReview)
            let target = try corpus.event("ben-toolbar")
            let model = corpus.scene.worlds.org.model
            let before = model.timeline(of: room).count { $0.sender == CorpusPerson.noor.userID }
            try await corpus.session.actions.react(to: target, in: room, with: "👍")
            try await corpus.scene.settle("Noor's reaction on the world") { model.timeline(of: room).count { $0.sender == CorpusPerson.noor.userID } > before }
        })
        steps.append(peerContent(.priya, at: CorpusTime.tuesday(hour: 15, minute: 20), row: row, key: "priya-code", [
            "msgtype": "m.text", "body": "Here is the inset I used:\n```\nlet inset = FabricMetric.cardGutter\n```",
            "format": "org.matrix.custom.html",
            "formatted_body": "<p>Here is the inset I used:</p><pre><code class=\"language-swift\">let inset = FabricMetric.cardGutter\n</code></pre>",
        ]))
        steps.append(peerContent(.ava, at: CorpusTime.tuesday(hour: 14, minute: 0), row: row, key: nil, ["msgtype": "m.text", "body": "@room the review moves to 3 PM", "m.mentions": ["room": true]]))
        steps.append(peerContent(.maya, at: CorpusTime.tuesday(hour: 14, minute: 5), row: row, key: nil, ["msgtype": "m.text", "body": "🎉🎉🎉"]))
        steps.append(peerContent(.chloe, at: CorpusTime.tuesday(hour: 14, minute: 10), row: row, key: nil,
            ["msgtype": "m.location", "body": "Studio, third floor", "geo_uri": "geo:59.3293,18.0686"]))
        steps.append(action(at: CorpusTime.tuesday(hour: 14, minute: 20)) { corpus in
            let room = try corpus.room(.designReview)
            let laptop = try await corpus.secondDevice(of: .priya)
            try await laptop.sync()
            let event = try await laptop.send(text: "From my laptop: the gutters hold at every width.", in: room)
            corpus.manifest.expect(.decrypted(event, in: room), for: row)
        })
        steps.append(action(at: CorpusTime.wednesday(hour: 9, minute: 12)) { corpus in
            let room = try corpus.room(.designReview)
            let mention = try corpus.event("ava-mention")
            let noor = CorpusPerson.noor
            let event = try await corpus.peerSends([
                "msgtype": "m.text", "body": .string("> <@ava:example.org> can you check the header capsules?\n\n\(noor.displayName), I can pair on it."),
                "format": "org.matrix.custom.html",
                "formatted_body": .string("<mx-reply><blockquote>can you check the header capsules?</blockquote></mx-reply><a href=\"https://matrix.to/#/\(noor.userID)\">\(noor.displayName)</a>, I can pair on it."),
                "m.mentions": ["user_ids": [.string(noor.userID)]],
                "m.relates_to": ["m.in_reply_to": ["event_id": .string(mention.rawValue)]],
            ], type: "m.room.message", from: .ben, in: room)
            corpus.manifest.expect(.decrypted(event, in: room), for: row)
        })
        for (minute, text) in [(16, "The Find button needs two more points of padding."), (17, "The Find button needs one more point of padding, and so does Pin.")] {
            steps.append(action(at: CorpusTime.wednesday(hour: 9, minute: minute)) { corpus in
                let room = try corpus.room(.designReview)
                let original = try corpus.event("noor-padding")
                let edit: JSONObject = [
                    "msgtype": "m.text", "body": .string("* " + text), "m.new_content": ["msgtype": "m.text", "body": .string(text)],
                    "m.relates_to": ["rel_type": "m.replace", "event_id": .string(original.rawValue)],
                ]
                let event = try await corpus.noorSends(edit, type: "m.room.message", kind: .edit, target: .event(original), thread: .main, in: room)
                corpus.manifest.expect(.event(event, in: room), for: row)
            })
        }
        steps.append(peerContent(.chloe, at: CorpusTime.wednesday(hour: 9, minute: 42), row: row, key: nil, [
            "msgtype": "m.text", "body": "Ben Ortiz: the pin needs the same.", "format": "org.matrix.custom.html",
            "formatted_body": "<a href=\"https://matrix.to/#/@ben:example.org\">Ben Ortiz</a>: the pin needs the same.",
            "m.mentions": ["user_ids": ["@ben:example.org"]],
        ]))
        steps.append(action(at: CorpusTime.wednesday(hour: 9, minute: 51)) { corpus in
            /* The peers keep `m.relates_to` in the cleartext of an encrypted event, as the spec asks (Client-Server API,
               "Relationships"), so Fabric aggregates their relations beside Noor's own: eleven peer reactions and
               Noor's, and three peer replies and Noor's. */
            corpus.manifest.expect(.reactions(on: try corpus.event("ben-toolbar"), count: 12), for: row)
            corpus.manifest.expect(.thread(root: try corpus.event("thread-root"), replies: 4), for: row)
            corpus.manifest.expect(.edited(try corpus.event("noor-padding"), times: 2), for: row)
        })
        steps.append(action(at: CorpusTime.wednesday(hour: 9, minute: 50)) { corpus in
            let room = try corpus.room(.designReview)
            let pinned = [try corpus.event("ben-toolbar"), try corpus.event("priya-code")]
            try await corpus.putState(as: .ava, in: room, type: "m.room.pinned_events", content: ["pinned": .array(pinned.map { .string($0.rawValue) })])
            corpus.manifest.expect(.state(room, type: "m.room.pinned_events", stateKey: ""), for: row)
        })
        return steps
    }

    // MARK: Row 5

    /// Row 5: three polls in Design Review on Tuesday afternoon: Ava's open poll with Noor's vote (through her send
    /// path), Priya's undisclosed one, and Bob's, which he ends.
    func pollSteps() -> [CorpusStep] {
        let row = CorpusRow.polls
        var steps: [CorpusStep] = [
            peerContent(.ava, type: "m.poll.start", at: CorpusTime.tuesday(hour: 16, minute: 0), row: row, key: "poll-open",
                Self.poll("Which toolbar layout do we ship?", kind: "m.disclosed", answers: ["Compact", "Spacious", "Unified"])),
        ]
        for (index, person) in [CorpusPerson.ben, .maya].enumerated() {
            steps.append(action(at: CorpusTime.tuesday(hour: 16, minute: 1 + index)) { corpus in
                let open = try corpus.event("poll-open")
                _ = try await corpus.peerSends(Self.vote(on: open, answer: "a\(index)"), type: "m.poll.response", from: person, in: try corpus.room(.designReview))
            })
        }
        steps.append(action(at: CorpusTime.tuesday(hour: 16, minute: 5)) { corpus in
            let room = try corpus.room(.designReview)
            let open = try corpus.event("poll-open")
            guard case .object(let vote) = Self.vote(on: open, answer: "a0") else {
                throw CorpusFailure.fabric("the vote is not an object")
            }
            let event = try await corpus.noorSends(vote, type: "m.poll.response", kind: .poll, target: .event(open), thread: .main, in: room)
            corpus.manifest.expect(.event(event, in: room), for: row)
        })
        steps.append(peerContent(.priya, type: "m.poll.start", at: CorpusTime.tuesday(hour: 16, minute: 10), row: row, key: nil,
            Self.poll("Lunch after the review?", kind: "m.undisclosed", answers: ["Yes", "No"])))
        steps.append(peerContent(.bob, type: "m.poll.start", at: CorpusTime.tuesday(hour: 16, minute: 20), row: row, key: "poll-ended",
            Self.poll("Ship the sidebar this week?", kind: "m.disclosed", answers: ["Yes", "Next week"])))
        steps.append(action(at: CorpusTime.tuesday(hour: 16, minute: 21)) { corpus in
            _ = try await corpus.peerSends(Self.vote(on: try corpus.event("poll-ended"), answer: "a0"), type: "m.poll.response", from: .alice, in: try corpus.room(.designReview))
        })
        steps.append(action(at: CorpusTime.tuesday(hour: 16, minute: 30)) { corpus in
            let room = try corpus.room(.designReview)
            let ended = try corpus.event("poll-ended")
            let end = try await corpus.peerSends([
                "m.text": [["body": "The poll has ended. Top answer: Yes"]], "m.relates_to": ["rel_type": "m.reference", "event_id": .string(ended.rawValue)],
            ], type: "m.poll.end", from: .bob, in: room)
            corpus.manifest.expect(.decrypted(end, in: room), for: row)
        })
        return steps
    }

    /// An `m.poll.start` content.
    static func poll(_ question: String, kind: String, answers: [String]) -> JSONValue {
        [
            "m.text": [["body": .string(question)]],
            "m.poll": [
                "kind": .string(kind), "max_selections": 1, "question": ["m.text": [["body": .string(question)]]],
                "answers": .array(answers.enumerated().map { index, answer in ["m.id": .string("a\(index)"), "m.text": [["body": .string(answer)]]] }),
            ],
        ]
    }

    /// An `m.poll.response` content choosing `answer` on `poll`.
    static func vote(on poll: EventId, answer: String) -> JSONValue {
        ["m.selections": [.string(answer)], "m.relates_to": ["rel_type": "m.reference", "event_id": .string(poll.rawValue)]]
    }

    // MARK: Row 7

    /// Row 7: "Fabric Community", unencrypted and public, with the 60 members, Release Bot's notices on Tuesday, two
    /// members leaving and a newcomer's hello.
    func communitySteps() -> [CorpusStep] {
        let row = CorpusRow.community
        let setUp = action(at: CorpusTime.monday(hour: 15, minute: 5)) { corpus in
            let room = try await corpus.createRoom(
                by: .ava, ["name": "Fabric Community", "topic": "Everything about Fabric", "preset": "public_chat", "invite": [.string(CorpusPerson.noor.userID)]])
            corpus.manifest.rooms[.community] = room
            let world = corpus.scene.worlds.org
            for number in 1...60 {
                let localpart = number < 10 ? "m0\(number)" : "m\(number)"
                let account = try world.routes.register(localpart, password: "corpus-\(localpart)-password", displayName: "Member \(number)")
                corpus.members[number] = account
                _ = try await corpus.request(account, on: world, .post, "join/\(DesignCorpus.segment(room.rawValue))", body: [:])
            }
            try await corpus.peer(.releaseBot).join(room)
            try await corpus.noorAccepts(room)
            corpus.manifest.expect(.room(room, named: "Fabric Community"), for: row)
            corpus.manifest.expect(.unencrypted(room), for: row)
        }
        var steps = [setUp, hideCommunityAlertsStep()]
        for (index, text) in ["Fabric 1.4 is out.", "Nightly build 2026-10-27 is ready.", "Release notes are on the wiki."].enumerated() {
            steps.append(action(at: CorpusTime.tuesday(hour: 12, minute: index)) { corpus in
                let room = try corpus.room(.community)
                let event = try await corpus.rawSend(as: try corpus.account(.releaseBot), in: room, type: "m.room.message", content: ["msgtype": "m.notice", "body": .string(text)])
                corpus.manifest.expect(.event(event, in: room), for: row)
            })
        }
        steps.append(action(at: CorpusTime.tuesday(hour: 12, minute: 10)) { corpus in
            let room = try corpus.room(.community)
            for number in [59, 60] {
                guard let member = corpus.members[number] else {
                    throw CorpusFailure.world("member \(number) was not registered")
                }
                _ = try await corpus.request(member, on: corpus.scene.worlds.org, .post, "rooms/\(DesignCorpus.segment(room.rawValue))/leave", body: [:])
            }
        })
        steps.append(action(at: CorpusTime.tuesday(hour: 12, minute: 20)) { corpus in
            let room = try corpus.room(.community)
            guard let member = corpus.members[7] else {
                throw CorpusFailure.world("member 7 was not registered")
            }
            let event = try await corpus.rawSend(as: member, in: room, type: "m.room.message", content: ["msgtype": "m.text", "body": "Hi all, first time here"])
            corpus.manifest.expect(.event(event, in: room), for: row)
        })
        return steps
    }

    // MARK: Row 8

    /// Row 8: the space "Fabric Design" holding Design Review, Glass Experiments and the subspace "Research" (three
    /// joined rooms, four not joined); the space "Fabric Team"; twelve small spaces.
    func spaceSteps() -> [CorpusStep] {
        let row = CorpusRow.spaces
        let setUp = action(at: CorpusTime.monday(hour: 15, minute: 10)) { corpus in
            let noor: JSONValue = [.string(CorpusPerson.noor.userID)]
            let photo = corpus.roomPhoto(seed: 8, named: "fabric-design.png")
            let design = try await corpus.createRoom(
                by: .maya,
                [
                    "name": "Fabric Design", "creation_content": ["type": "m.space"], "invite": noor,
                    "initial_state": [["type": "m.room.avatar", "state_key": "", "content": ["url": .string(photo)]]],
                ])
            let research = try await corpus.createRoom(by: .maya, ["name": "Research", "creation_content": ["type": "m.space"], "invite": noor])
            corpus.manifest.rooms[.fabricDesign] = design
            corpus.manifest.rooms[.research] = research
            let names = ["Interviews", "Usability Notes", "Prototypes", "Archive 2025", "Field Studies", "Recruiting", "Readouts"]
            var children: [RoomId] = []
            for (index, name) in names.enumerated() {
                let joined = index < 3
                let child = try await corpus.createRoom(by: .maya, joined ? ["name": .string(name), "invite": noor] : ["name": .string(name), "preset": "public_chat"])
                corpus.manifest.rooms[.researchRoom(index)] = child
                children.append(child)
            }
            for child in children {
                try await corpus.putState(as: .maya, in: research, type: "m.space.child", stateKey: child.rawValue, content: ["via": ["example.org"]])
            }
            var designChildren = [research]
            for room in [CorpusRoom.designReview, .glassExperiments] {
                if let known = corpus.manifest.rooms[room] {
                    designChildren.append(known)
                }
            }
            for child in designChildren {
                try await corpus.putState(as: .maya, in: design, type: "m.space.child", stateKey: child.rawValue, content: ["via": ["example.org"]])
            }
            let team = try await corpus.createRoom(by: .ava, ["name": "Fabric Team", "creation_content": ["type": "m.space"], "invite": noor])
            corpus.manifest.rooms[.fabricTeam] = team
            var spaces = [design, research, team]
            for number in 1...12 {
                let space = try await corpus.createRoom(by: .sam, ["name": .string("Space \(number)"), "creation_content": ["type": "m.space"], "invite": noor])
                corpus.manifest.rooms[.smallSpace(number)] = space
                spaces.append(space)
            }
            for space in spaces {
                try await corpus.noorAccepts(space, named: false)
                corpus.manifest.expect(.space(space), for: row)
            }
            for child in children.prefix(3) {
                try await corpus.noorAccepts(child, named: false)
                corpus.manifest.expect(.room(child, named: names[children.firstIndex(of: child) ?? 0]), for: row)
            }
            corpus.manifest.expect(.state(design, type: "m.space.child", stateKey: research.rawValue), for: row)
            corpus.manifest.expect(.room(design, named: "Fabric Design"), for: row)
            corpus.manifest.expect(.roomPhoto(design), for: row)
        }
        return [setUp]
    }

    // MARK: Row 9

    /// Row 9: Sam's invite to "Book Club" and Mallory's to "Free Crypto", whose topic carries a link; Noor answers
    /// neither.
    func inviteSteps() -> [CorpusStep] {
        [
            action(at: CorpusTime.monday(hour: 15, minute: 20)) { corpus in
                let noor: JSONValue = [.string(CorpusPerson.noor.userID)]
                let book = try await corpus.createRoom(by: .sam, ["name": "Book Club", "invite": noor])
                let photo = corpus.roomPhoto(seed: 9, named: "free-crypto.png")
                let crypto = try await corpus.createRoom(
                    by: .mallory,
                    [
                        "name": "Free Crypto", "topic": "Claim yours at https://free-crypto.example.net", "invite": noor,
                        "initial_state": [["type": "m.room.avatar", "state_key": "", "content": ["url": .string(photo)]]],
                    ])
                corpus.manifest.rooms[.bookClub] = book
                corpus.manifest.rooms[.freeCrypto] = crypto
                corpus.manifest.expect(.invited(book), for: .invites)
                corpus.manifest.expect(.invited(crypto), for: .invites)
                corpus.manifest.expect(.roomPhoto(crypto), for: .invites)
            }
        ]
    }

    // MARK: Row 11

    /// Row 11: Ava's "Team Stickers" pack in Design Review (`m.room.image_pack`, state key `team`, eight stickers),
    /// which Noor enables for every room through her account's `m.image_pack.rooms` edit.
    func accountDataSteps() -> [CorpusStep] {
        [
            action(at: CorpusTime.tuesday(hour: 16, minute: 40)) { corpus in
                let room = try corpus.room(.designReview)
                let images = corpus.hostStickers().enumerated().map { index, url in
                    JSONObject.Member(key: JSONKey("sticker\(index + 1)"), value: [
                        "url": .string(url), "body": .string("Sticker \(index + 1)"),
                        "info": ["w": 128, "h": 128, "mimetype": "image/png", "size": .number(JSONNumber(CorpusFile.sticker(seed: index + 1).bytes().count))],
                    ])
                }
                try await corpus.putState(
                    as: .ava, in: room, type: "m.room.image_pack", stateKey: "team",
                    content: ["pack": ["display_name": "Team Stickers", "usage": ["sticker"]], "images": .object(JSONObject(members: images))])
                corpus.manifest.expect(.state(room, type: "m.room.image_pack", stateKey: "team"), for: .accountData)
            },
            action(at: CorpusTime.tuesday(hour: 16, minute: 42)) { corpus in
                let room = try corpus.room(.designReview)
                let keyed = try KeyedDocumentEdit(.imagePackRooms(.enable(room, StateKey("team"))))
                _ = try await corpus.session.surface.commands.submit(try Command(EditSharedDocumentCommand(keyed), lane: keyed.lane, origin: .ui))
                corpus.manifest.expect(.packEnabled(room, stateKey: "team"), for: .accountData)
            },
        ] + recentEmojiSteps() + [stickerStep()]
    }

    // MARK: Row 12

    /// Row 12: "Old Project", which Ava replaces on Monday afternoon: the new room names it as its predecessor and its
    /// tombstone names the new room.
    func upgradeSteps() -> [CorpusStep] {
        [
            action(at: CorpusTime.monday(hour: 15, minute: 30)) { corpus in
                let noor: JSONValue = [.string(CorpusPerson.noor.userID)]
                let old = try await corpus.createRoom(by: .ava, ["name": "Old Project", "invite": noor])
                corpus.manifest.rooms[.oldProject] = old
                try await corpus.noorAccepts(old, named: false)
                _ = try await corpus.rawSend(as: try corpus.account(.ava), in: old, type: "m.room.message", content: ["msgtype": "m.text", "body": "Moving to the new room."])
                let successor = try await corpus.createRoom(
                    by: .ava, ["name": "Old Project", "invite": noor, "creation_content": ["predecessor": ["room_id": .string(old.rawValue)]]])
                corpus.manifest.rooms[.oldProjectSuccessor] = successor
                try await corpus.putState(
                    as: .ava, in: old, type: "m.room.tombstone", content: ["body": "This room has been replaced", "replacement_room": .string(successor.rawValue)])
                corpus.manifest.expect(.successor(of: old, is: successor), for: .upgrade)
            }
        ]
    }

    // MARK: Row 13

    /// Row 13: "Announcements", where only power level 100 may send (`events_default` 100) and Ava posts.
    func announcementSteps() -> [CorpusStep] {
        [
            action(at: CorpusTime.monday(hour: 15, minute: 40)) { corpus in
                let room = try await corpus.createRoom(by: .ava, ["name": "Announcements", "invite": [.string(CorpusPerson.noor.userID)]])
                corpus.manifest.rooms[.announcements] = room
                try await corpus.putState(as: .ava, in: room, type: "m.room.power_levels", content: [
                    "users": .object(JSONObject(members: [JSONObject.Member(key: JSONKey(CorpusPerson.ava.userID), value: 100)])), "users_default": 0, "events_default": 100, "state_default": 50, "ban": 50,
                    "kick": 50, "redact": 50, "invite": 50,
                ])
                try await corpus.noorAccepts(room)
                let event = try await corpus.rawSend(as: try corpus.account(.ava), in: room, type: "m.room.message", content: ["msgtype": "m.text", "body": "The office is closed on Friday."])
                corpus.manifest.expect(.event(event, in: room), for: .announcements)
                corpus.manifest.expect(.state(room, type: "m.room.power_levels", stateKey: ""), for: .announcements)
            }
        ]
    }

    // MARK: Row 14

    /// Row 14: "Knock Club", a public room whose join rule is `knock`, listed in `example.org`'s directory.
    func knockSteps() -> [CorpusStep] {
        [
            action(at: CorpusTime.monday(hour: 15, minute: 50)) { corpus in
                let room = try await corpus.createRoom(
                    by: .alice, ["name": "Knock Club", "topic": "Ask to join", "preset": "public_chat",
                                 "initial_state": [["type": "m.room.join_rules", "state_key": "", "content": ["join_rule": "knock"]]]])
                corpus.manifest.rooms[.knockClub] = room
                corpus.scene.worlds.org.routes.publish(
                    DirectoryEntry(room: room, name: "Knock Club", topic: "Ask to join", alias: nil, joinedMembers: 1, joinRule: "knock", worldReadable: false, guestCanJoin: false))
                corpus.manifest.expect(.listedInDirectory(room), for: .knock)
            }
        ]
    }

    // MARK: Row 15

    /// Row 15: a message in Design Review from a Priya device that never shares its session's key: the device's
    /// own `m.room.encrypted` event under a session no one ever received.
    func undecryptableSteps() -> [CorpusStep] {
        [
            action(at: CorpusTime.wednesday(hour: 9, minute: 44)) { corpus in
                let room = try corpus.room(.designReview)
                let laptop = try await corpus.secondDevice(of: .priya)
                let device = try corpus.secondDeviceAccount(of: .priya)
                let event = try await corpus.rawSend(as: device, in: room, type: "m.room.encrypted", content: [
                    "algorithm": "m.megolm.v1.aes-sha2", "ciphertext": "AwgAEnACgAkLmt6qF84IK++J7UDH2Za1YVchHyprqTqsg2yyOwAtHaZTwyNg37afzg8f3r9IsN9r",
                    "device_id": .string(device.deviceId.rawValue), "sender_key": .string(laptop.identityKey),
                    "session_id": "corpusSessionNeverShared0000000000000000000",
                ])
                corpus.manifest.expect(.event(event, in: room), for: .undecryptable)
            }
        ]
    }

    // MARK: Row 22

    /// Row 22: "Climbing Club", public and world-readable, in the directory and never joined; "Old Office", from which
    /// Maya removes Noor; "Spam Hub", where Mallory bans her; and "Weekend Plans", which Noor leaves through the
    /// window's room actions.
    func heldRoomSteps() -> [CorpusStep] {
        let row = CorpusRow.heldRooms
        let noor: JSONValue = [.string(CorpusPerson.noor.userID)]
        return [
            action(at: CorpusTime.monday(hour: 16, minute: 0)) { corpus in
                let room = try await corpus.createRoom(
                    by: .sam, ["name": "Climbing Club", "topic": "Saturdays at the crag", "preset": "public_chat",
                               "initial_state": [["type": "m.room.history_visibility", "state_key": "", "content": ["history_visibility": "world_readable"]]]])
                corpus.manifest.rooms[.climbingClub] = room
                corpus.scene.worlds.org.routes.publish(
                    DirectoryEntry(room: room, name: "Climbing Club", topic: "Saturdays at the crag", alias: nil, joinedMembers: 1, joinRule: "public", worldReadable: true, guestCanJoin: false))
                corpus.manifest.expect(.listedInDirectory(room), for: row)
            },
            action(at: CorpusTime.monday(hour: 16, minute: 5)) { corpus in
                let room = try await corpus.createRoom(by: .maya, ["name": "Old Office", "invite": noor])
                corpus.manifest.rooms[.oldOffice] = room
                try await corpus.noorAccepts(room)
                _ = try await corpus.request(
                    try corpus.account(.maya), on: corpus.scene.worlds.org, .post, "rooms/\(DesignCorpus.segment(room.rawValue))/kick",
                    body: ["user_id": .string(CorpusPerson.noor.userID), "reason": "The office moved."])
                corpus.manifest.expect(.left(room), for: row)
            },
            action(at: CorpusTime.monday(hour: 16, minute: 10)) { corpus in
                let room = try await corpus.createRoom(by: .mallory, ["name": "Spam Hub", "invite": noor])
                corpus.manifest.rooms[.spamHub] = room
                try await corpus.noorAccepts(room)
                try await corpus.putState(
                    as: .mallory, in: room, type: "m.room.member", stateKey: CorpusPerson.noor.userID, content: ["membership": "ban", "reason": "No reason given"])
                corpus.manifest.expect(.banned(room), for: row)
            },
            action(at: CorpusTime.monday(hour: 16, minute: 15)) { corpus in
                let room = try await corpus.createRoom(by: .ava, ["name": "Weekend Plans", "invite": noor])
                corpus.manifest.rooms[.leftRoom] = room
                try await corpus.noorAccepts(room)
                let model = corpus.scene.worlds.org.model
                let user = try corpus.user(.noor)
                _ = try await corpus.session.actions.leave(room)
                try await corpus.scene.settle("Noor's leave of Weekend Plans") { model.membership(of: user, in: room) == "leave" }
                corpus.manifest.expect(.left(room), for: row)
            },
        ]
    }

    // MARK: Steps

    /// A step that runs `body` with the corpus at `instant`.
    func action(at instant: Duration, _ body: @escaping @MainActor (DesignCorpus) async throws -> Void) -> CorpusStep {
        CorpusStep(
            row: .cast, room: nil, line: CorpusLine(from: .noor, at: instant, text: ""),
            kind: .action { [unowned self] in try await body(self) })
    }

    /// A message of `line` into the corpus room `room`, which an earlier step makes.
    func deferredMessage(_ line: CorpusLine, row: CorpusRow, room: CorpusRoom, expectation: CorpusStepExpectation) -> CorpusStep {
        action(at: line.at) { corpus in
            let target = try corpus.room(room)
            if line.from == .noor {
                let event = try await corpus.noorSends(line.text, in: target)
                corpus.manifest.expect(.event(event, in: target), for: row)
            } else {
                let event = try await corpus.peerSends(line.text, from: line.from, in: target)
                switch expectation {
                case .decrypted: corpus.manifest.expect(.decrypted(event, in: target), for: row)
                case .stored: corpus.manifest.expect(.event(event, in: target), for: row)
                case .none: break
                }
            }
        }
    }

    /// `person`'s Design Review event of `type` with `content` at `instant`, expected decrypted, kept under `key`.
    func peerContent(_ person: CorpusPerson, type: String = "m.room.message", at instant: Duration, row: CorpusRow, key: String?, _ content: JSONValue) -> CorpusStep {
        action(at: instant) { corpus in
            let room = try corpus.room(.designReview)
            let event = try await corpus.peerSends(content, type: type, from: person, in: room)
            if let key {
                corpus.events[key] = event
            }
            corpus.manifest.expect(.decrypted(event, in: room), for: row)
        }
    }

    /// `person`'s reply in the Design Review thread.
    func threadReply(from person: CorpusPerson, at instant: Duration, text: String) -> CorpusStep {
        action(at: instant) { corpus in
            let room = try corpus.room(.designReview)
            let root = try corpus.event("thread-root")
            let event = try await corpus.peerSends([
                "msgtype": "m.text", "body": .string(text),
                "m.relates_to": ["rel_type": "m.thread", "event_id": .string(root.rawValue), "is_falling_back": true, "m.in_reply_to": ["event_id": .string(root.rawValue)]],
            ], type: "m.room.message", from: person, in: room)
            corpus.manifest.expect(.decrypted(event, in: room), for: .designReview)
        }
    }

    // MARK: Requests

    /// The room `role` an earlier step made.
    func room(_ role: CorpusRoom) throws -> RoomId {
        guard let room = manifest.rooms[role] else {
            throw CorpusFailure.missingRoom("\(role)")
        }
        return room
    }

    /// The event an earlier step kept under `key`.
    func event(_ key: String) throws -> EventId {
        guard let event = events[key] else {
            throw CorpusFailure.missingRoom("the event \(key)")
        }
        return event
    }

    /// `person`'s first device.
    func account(_ person: CorpusPerson) throws -> ModelAccount {
        guard let account = accounts[person] else {
            throw CorpusFailure.world("\(person) has no account")
        }
        return account
    }

    /// The room `person` creates with the `createRoom` body `body`, unencrypted.
    func createRoom(by person: CorpusPerson, _ body: JSONValue) async throws -> RoomId {
        _ = try await peer(person)
        let answer = try await request(try account(person), on: try world(of: person), .post, "createRoom", body: body)
        guard case .object(let object) = answer, case .string(let id) = object[JSONKey("room_id")], let room = try? RoomId(id) else {
            throw CorpusFailure.world("createRoom answered \(answer)")
        }
        return room
    }

    /// `account`'s event of `type` with `content` in `room`, sent as its device sends one; the event's ID.
    func rawSend(as account: ModelAccount, in room: RoomId, type: String, content: JSONValue) async throws -> EventId {
        let answer = try await request(
            account, on: scene.worlds.org, .put, "rooms/\(Self.segment(room.rawValue))/send/\(Self.segment(type))/corpus-\(UUID().uuidString)", body: content)
        guard case .object(let object) = answer, case .string(let id) = object[JSONKey("event_id")], let event = try? EventId(id) else {
            throw CorpusFailure.world("send answered \(answer)")
        }
        return event
    }

    /// One client-API request of `account`'s device to `world`; the answer's body, or a failure unless it succeeded.
    func request(_ account: ModelAccount, on world: DesignWorld, _ method: FabricAPI.HTTPMethod, _ path: String, body: JSONValue) async throws -> JSONValue {
        let request = ServerRequest(method, "/_matrix/client/v3/" + path, body: .bytes(body.encoded()), caller: .bearer(account.accessToken))
        let reply = await world.server.exchange(request)
        guard case .answered(let answer) = reply, (200..<300).contains(answer.status) else {
            throw CorpusFailure.world("\(method) \(path): \(reply)")
        }
        return (try? JSONDocument.parse(answer.body).root.value()) ?? .null
    }

    /// The path prefixes of every send into `room`, with the room ID encoded as FabricNet and the corpus encode it.
    static func sendPrefixes(of room: RoomId) -> [String] {
        let encodings = [segment(room.rawValue), room.rawValue.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? room.rawValue]
        return Array(Set(encodings)).sorted().map { "/_matrix/client/v3/rooms/\($0)/send/" }
    }
}

/// Who owns a corpus part the in-process worlds cannot make yet: one case for each line W14.17 routed to a package
/// outside it (`.build/run17/elsewhere.jsonl`).
enum CorpusOwner: String, Sendable, CaseIterable {
    /// F-PEER's peer gaps: `InProcessPeer` has no SAS with the v2 MAC, no cross-signing keys, no identity reset and no
    /// way to hold a Megolm session key back and share it later.
    case peerGaps = "F-PEER peer gaps"
    /// The FabricTestServer fork and routes line: `MemoryHomeserver.fork` and `ServerModel.fork` for
    /// `DesignCorpusTemplate`, and `ServerModel` routes for redaction, typing, knocking, upgrades and `createRoom`'s
    /// `room_version`.
    case testServerForkAndRoutes = "FabricTestServer fork and routes"
    /// The freshness-board line: the runtime never feeds `FreshnessBoard`, so no list or timeline reports catching up or
    /// offline, and nothing the window selects from the board can be seen.
    case freshnessBoard = "freshness board"
    /// W14.3's `RoomActions.setTag(_:order:)`, Fabric's action for a user tag.
    case setTag = "W14.3 setTag"
    /// W14.4's server-trouble state: the grey triangle of a joined room whose server fails.
    case serverTrouble = "W14.4 server trouble"
}

/// A part of a corpus row that waits on its owner (`DesignCorpus.owedRows`).
enum OwedPart: Sendable, CaseIterable {
    /// Row 2: Alice verified by SAS through the window's verification sheet.
    case aliceVerifiedBySAS
    /// Row 3: Bob typing.
    case bobTyping
    /// Row 4: Noor's Undo Send and Maya's removal of a message.
    case undoSendAndRemoval
    /// Row 10: `u.Projects` written by Fabric's own action (the corpus writes it with Noor's device's request today).
    case userTagThroughFabric
    /// Row 12: the upgrade made through the world's upgrade route (Ava's own requests make it today).
    case upgradeRoute
    /// Row 14: room version 7 and the knock itself.
    case knockRoomVersionAndKnock
    /// Row 15: the message whose key arrives one clock step later.
    case lateKey
    /// Row 16: Priya verified, then resetting her identity, and the send the trust policy blocks.
    case priyaVerifiedThenReset
    /// Row 17: "Offline · Fabric will reconnect", which the list and the timeline read from the freshness board.
    case offlineLine
    /// Row 18: the grey triangle of `#federation-test`, joined and hosted on `example.net` while that world answers 502.
    case joinedRoomServerTrouble
    /// Row 19: "This Mac isn't verified", which needs Noor's cross-signing identity.
    case macNotVerified
    /// Row 19: the health states the window selects from the freshness board (the catch-up's progress among them).
    case healthFromFreshness
    /// Row 20: the account built once into `DesignCorpusTemplate` and cloned, rather than synced in its scene.
    case largeAccountTemplate

    /// Whether the part is the whole row, so the row is covered by its owner alone (row 16, whose every part needs the
    /// peers' verification); any other owed part leaves the rest of its row to be built here.
    var isWholeRow: Bool {
        switch self {
        case .priyaVerifiedThenReset: true
        default: false
        }
    }

    /// The package or line that owns the part.
    var owner: CorpusOwner {
        switch self {
        case .aliceVerifiedBySAS, .lateKey, .priyaVerifiedThenReset, .macNotVerified: .peerGaps
        case .bobTyping, .undoSendAndRemoval, .upgradeRoute, .knockRoomVersionAndKnock, .largeAccountTemplate: .testServerForkAndRoutes
        case .offlineLine, .healthFromFreshness: .freshnessBoard
        case .userTagThroughFabric: .setTag
        case .joinedRoomServerTrouble: .serverTrouble
        }
    }
}
