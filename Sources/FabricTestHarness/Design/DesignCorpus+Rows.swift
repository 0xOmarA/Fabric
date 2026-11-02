internal import FabricCore
internal import FabricJSON
internal import Foundation

/// The rows of DESIGN.md 5.2's corpus table. Each row makes its data on the server (nio peers, raw requests, Fabric's
/// own actions) and records what Fabric's store must then hold.
extension DesignCorpus {
    /// Row 1: the people with their display names, the 60 members, and the second Fabric account "Omar (Work)".
    func seedAccounts() async throws(CorpusFailure) {
        let me = try await account(.me)
        try await harness { () async throws(HarnessFailure) in
            try await CorpusRegistration.setDisplayName(CorpusPerson.me.displayName, of: me, on: instance)
        }
        for person in CorpusPerson.named + CorpusPerson.members {
            _ = try await account(person)
        }
        let work = try await account(.work)
        try await fabric.signInSecondAccount(work, on: proxy.url.absoluteString)
        expect(.secondAccount(work.userID), for: .accounts)
    }

    /// Row 2: the encrypted DM with Alice, 20 messages in runs from both sides, a photo, and Alice's read receipt on
    /// the last own message.
    func seedAliceDirect() async throws(CorpusFailure) {
        let alice = try await account(.alice)
        let room = try await createRoom(.aliceDirect, by: .alice, RoomOptions(encryption: .encrypted, direct: .direct), invite: [.me])
        try await fabricJoin(room)
        try await fabric.markDirect(room, with: alice.userID)
        try await sync(.alice)
        expect(.room(room, named: CorpusPerson.alice.displayName), for: .aliceDirect)
        expect(.direct(room), for: .aliceDirect)
        expect(.encrypted(room), for: .aliceDirect)
        let script: [ScriptLine] = [
            .them("Hey! Are we still on for the design sync tomorrow?"), .them("I put the new mockups in the shared folder"),
            .mine("Yes, 10 works for me"), .mine("I'll bring the notes from last week"), .photo("Sidebar mockup.png"),
            .them("What do you think of the sidebar?"), .mine("Looks great"), .mine("The spacing feels right now"),
            .mine("Maybe a bit more contrast on the previews?"), .them("Good call"), .them("I'll tweak it tonight"),
            .them("Also, the pinned grid finally centres the last line"), .mine("Nice!"), .mine("Send me the build when it's ready"),
            .them("Will do"), .them("Probably around 6"), .mine("Perfect"), .them("See you tomorrow then"), .mine("See you!"),
            .mine("Thanks for pushing this through"),
        ]
        let last = try await play(script, in: room, them: .alice, row: .aliceDirect)
        if let last {
            _ = try await raw(.alice, .post, "/_matrix/client/v3/rooms/\(CorpusRegistration.escaped(room.rawValue))/receipt/m.read/\(CorpusRegistration.escaped(last.rawValue))", [:])
            expect(.readBy(alice.userID, event: last, in: room), for: .aliceDirect)
        }
        _ = try await verify(.alice)
        expect(.verified(alice.userID), for: .aliceDirect)
    }

    /// Row 3: the encrypted DM with Bob, unverified; Bob typing; Fabric's last message refused by the proxy (403).
    func seedBobDirect() async throws(CorpusFailure) {
        let bob = try await account(.bob)
        let room = try await createRoom(.bobDirect, by: .bob, RoomOptions(encryption: .encrypted, direct: .direct), invite: [.me])
        try await fabricJoin(room)
        try await fabric.markDirect(room, with: bob.userID)
        try await sync(.bob)
        expect(.room(room, named: CorpusPerson.bob.displayName), for: .bobDirect)
        expect(.encrypted(room), for: .bobDirect)
        _ = try await play(
            [.them("Did you see the new filter menu?"), .mine("Not yet, sending me a link?"), .them("It's in the build from this morning"), .them("One sec")],
            in: room, them: .bob, row: .bobDirect)
        let local = room.rawValue.dropFirst().prefix { $0 != ":" }
        let path = "/rooms/[^/]*\(NSRegularExpression.escapedPattern(for: String(local)))[^/]*/send/"
        let rule = try await harness { () async throws(HarnessFailure) -> ProxyRuleID in
            try await proxy.addRule(
                ProxyMatch(method: .put, path: path),
                .replace(ReplacementResponse(status: 403, body: .json(["errcode": "M_FORBIDDEN", "error": "Refused by the design corpus"])), forward: .never))
        }
        try await fabric.send(type: "m.room.message", content: JSONObject(members: [.init(key: "msgtype", value: "m.text"), .init(key: "body", value: "Sounds good, talk soon")]), in: room)
        expect(.failedSend(room), for: .bobDirect)
        failedSendRules.append(rule)
        _ = try await raw(.bob, .put, "/_matrix/client/v3/rooms/\(CorpusRegistration.escaped(room.rawValue))/typing/\(CorpusRegistration.escaped(bob.userID.rawValue))", ["typing": true, "timeout": 300_000])
    }

    /// Row 4: Design Review, the encrypted group of five, with runs, replies, a thread, reactions, edits, removals,
    /// photos, a PDF, audio, a sticker, a location, code, mentions, an emoji-only message and a lull.
    func seedDesignReview() async throws(CorpusFailure) {
        let people: [CorpusPerson] = [.alice, .bob, .priya, .sam]
        let room = try await createRoom(
            .designReview, by: .alice, RoomOptions(name: "Design Review", encryption: .encrypted), invite: [.me, .bob, .priya, .sam])
        for person in [CorpusPerson.bob, .priya, .sam] {
            try await join(person, room)
        }
        try await fabricJoin(room)
        for person in people {
            try await sync(person)
            expect(.member(try await account(person).userID, named: person.displayName, in: room), for: .accounts)
        }
        expect(.room(room, named: "Design Review"), for: .designReview)
        expect(.encrypted(room), for: .designReview)
        expect(.members(room, atLeast: 5), for: .designReview)
        let row = CorpusRow.designReview
        let agenda = try await said(.alice, "Morning all, the agenda for today's review is in the doc", in: room, row: row)
        _ = try await said(.alice, "First up: the sidebar redesign", in: room, row: row)
        let filter = try await said(.bob, "I left comments on the filter menu", in: room, row: row)
        let spacing = try await said(.priya, "Same here, mostly about spacing", in: room, row: row)
        let mine = try await fabricSay("Thanks, I'll go through them after lunch", in: room, witness: .alice)
        expect(.event(mine, in: room), for: row)
        let composer = try await said(.sam, "Can we also look at the composer?", in: room, row: row)
        let adjacentReply = try await send(
            .bob, type: "m.room.message",
            content: ["msgtype": "m.text", "body": "Yes please, the plus button feels small", "m.relates_to": ["m.in_reply_to": ["event_id": .string(composer.rawValue)]]],
            in: room)
        expect(.decrypted(adjacentReply, in: room), for: row)
        for (index, line) in [
            "Adding it to the list", "Sidebar first though", "The rows look right at 86 points", "And the unread dot is centred now",
            "Pinned grid next", "Nine pins max", "Partial lines centred", "Groups get composites", "OK moving on",
        ].enumerated() {
            _ = try await said(index % 2 == 0 ? .alice : .priya, line, in: room, row: row)
        }
        let farReply = try await send(
            .priya, type: "m.room.message",
            content: ["msgtype": "m.text", "body": "Back to the filter menu: agreed on all points", "m.relates_to": ["m.in_reply_to": ["event_id": .string(filter.rawValue)]]],
            in: room)
        expect(.decrypted(farReply, in: room), for: row)
        try await seedThread(in: room, row: row)
        try await seedReactions(in: room, agenda: agenda, spacing: spacing, composer: composer, mine: mine, row: row)
        try await seedEditsAndRemovals(in: room, row: row)
        try await seedDesignReviewMedia(in: room, row: row)
        try await seedDesignReviewText(in: room, row: row)
    }

    /// Row 4's thread: a root by Alice and five replies, the last one (unread) after Fabric's own reply.
    private func seedThread(in room: RoomId, row: CorpusRow) async throws(CorpusFailure) {
        let root = try await said(.alice, "Thread: icon choices for the toolbar", in: room, row: row)
        func threaded(_ text: String) -> JSONValue {
            ["msgtype": "m.text", "body": .string(text), "m.relates_to": ["rel_type": "m.thread", "event_id": .string(root.rawValue), "is_falling_back": true, "m.in_reply_to": ["event_id": .string(root.rawValue)]]]
        }
        for (person, text) in [(CorpusPerson.bob, "square.and.pencil for Compose"), (.priya, "Agreed"), (.sam, "And the filter glyph for the menu")] {
            expect(.decrypted(try await send(person, type: "m.room.message", content: threaded(text), in: room), in: room), for: row)
        }
        guard case .object(let content) = threaded("Works for me") else {
            return
        }
        expect(.event(try await fabricSend(type: "m.room.message", content: content, in: room, witness: .alice), in: room), for: row)
        expect(.decrypted(try await send(.alice, type: "m.room.message", content: threaded("Great, locking these in"), in: room), in: room), for: row)
        expect(.thread(root: root, replies: 5, in: room), for: row)
    }

    /// Row 4's reactions: Fabric's own heart, three thumbs up, ‼️, 🎉, and twelve reactions of five kinds on one message.
    private func seedReactions(in room: RoomId, agenda: EventId, spacing: EventId, composer: EventId, mine: EventId, row: CorpusRow) async throws(CorpusFailure)
    {
        try await fabric.react(to: spacing, in: room, with: "❤️")
        for person in [CorpusPerson.alice, .bob, .sam] {
            _ = try await react(person, to: composer, "👍", in: room)
        }
        _ = try await react(.bob, to: mine, "‼️", in: room)
        _ = try await react(.sam, to: mine, "🎉", in: room)
        let twelve: [(CorpusPerson, String)] = [
            (.bob, "👍"), (.priya, "👍"), (.sam, "👍"), (.me, "👍"), (.bob, "❤️"), (.priya, "❤️"), (.sam, "❤️"), (.bob, "😂"), (.priya, "😂"),
            (.sam, "🎉"), (.bob, "🎉"), (.priya, "👀"),
        ]
        for (person, key) in twelve {
            if person == .me {
                try await fabric.react(to: agenda, in: room, with: key)
            } else {
                _ = try await react(person, to: agenda, key, in: room)
            }
        }
        expect(.reactions(on: agenda, atLeast: 12, in: room), for: row)
        expect(.reactions(on: composer, atLeast: 3, in: room), for: row)
        expect(.reactions(on: spacing, atLeast: 1, in: room), for: row)
        expect(.reactions(on: mine, atLeast: 2, in: room), for: row)
    }

    /// Row 4's edits and removals: an own message edited twice, an own unsend and a moderator's removal.
    private func seedEditsAndRemovals(in room: RoomId, row: CorpusRow) async throws(CorpusFailure) {
        let edited = try await fabricSay("The new spacing is 10 pt", in: room, witness: .alice)
        for text in ["The new spacing is 12 pt", "The new spacing is 11 pt"] {
            let edit = JSONObject(members: [
                .init(key: "msgtype", value: "m.text"), .init(key: "body", value: .string("* " + text)),
                .init(key: "m.new_content", value: ["msgtype": "m.text", "body": .string(text)]),
                .init(key: "m.relates_to", value: ["rel_type": "m.replace", "event_id": .string(edited.rawValue)]),
            ])
            _ = try await fabricSend(type: "m.room.message", content: edit, in: room, witness: .alice)
        }
        expect(.edited(edited, in: room), for: row)
        let unsent = try await fabricSay("Ignore that, wrong room", in: room, witness: .alice)
        try await fabric.redact(unsent, in: room)
        expect(.redacted(unsent, in: room), for: row)
        let offTopic = try await say(.bob, "Off-topic: anyone want lunch?", in: room)
        _ = try await raw(.alice, .put, "/_matrix/client/v3/rooms/\(CorpusRegistration.escaped(room.rawValue))/redact/\(CorpusRegistration.escaped(offTopic.rawValue))/\(UUID().uuidString)", ["reason": "Off-topic"])
        expect(.redacted(offTopic, in: room), for: row)
    }

    /// Row 4's media: three photos within 10 s, ten photos within 30 s, a PDF, an audio file with a waveform and a
    /// sticker from the room's image pack.
    private func seedDesignReviewMedia(in room: RoomId, row: CorpusRow) async throws(CorpusFailure) {
        for number in 1...3 {
            expect(.decrypted(try await sendMedia(.alice, Self.toolbarPhoto(number), in: room), in: room), for: row)
        }
        for number in 1...10 {
            expect(.decrypted(try await sendMedia(.sam, Self.moodboardPhoto(number), in: room), in: room), for: row)
        }
        expect(.decrypted(try await sendMedia(.priya, CorpusMedia(kind: "file", name: "Review notes.pdf", encryption: .encrypted), in: room), in: room), for: row)
        expect(
            .decrypted(try await sendMedia(.bob, CorpusMedia(kind: "audio", name: "Voice note.wav", encryption: .encrypted, extra: Self.audioWaveform), in: room), in: room),
            for: row)
        let sticker = try await uploadPNG(.alice, colour: [250, 190, 60])
        try await state(
            .alice, in: room, type: "m.room.image_pack", key: "review",
            content: ["pack": ["display_name": "Review Stickers"], "images": ["thumbsup": ["url": .string(sticker), "body": "Thumbs up", "info": ["w": 128, "h": 128, "mimetype": "image/png"]]]])
        let stickerEvent = try await send(.alice, type: "m.sticker", content: ["body": "Thumbs up", "url": .string(sticker), "info": ["w": 128, "h": 128, "mimetype": "image/png"]], in: room)
        expect(.decrypted(stickerEvent, in: room), for: row)
    }

    /// Row 4's audio file's waveform (`org.matrix.msc1767.audio`): 40 samples of a rising and falling tone.
    static let audioWaveform: JSONValue = [
        "org.matrix.msc1767.audio": ["duration": 3000, "waveform": .array(DesignCorpus.waveformSamples.map { .number(JSONNumber($0)) })]
    ]

    /// The waveform's samples, 0 to 1000.
    static let waveformSamples: [Int] = (0..<40).map { sample in Int((abs(sin(Double(sample) / 3)) * 1000).rounded()) }

    /// Row 4's photo `number` of the three sent within 10 s.
    static func toolbarPhoto(_ number: Int) -> CorpusMedia {
        CorpusMedia(kind: "image", name: "Toolbar \(number).png", encryption: .encrypted, colour: [70 &+ number &* 30, 110, 180])
    }

    /// Row 4's photo `number` of the ten sent within 30 s.
    static func moodboardPhoto(_ number: Int) -> CorpusMedia {
        CorpusMedia(kind: "image", name: "Moodboard \(number).png", encryption: .encrypted, width: 480, height: 640, colour: [200, 80 &+ number &* 12, 90])
    }

    /// Row 4's text kinds: a location, a code block, a mention of Fabric's user, `@room`, an emoji-only message and a
    /// lull before the last message.
    private func seedDesignReviewText(in room: RoomId, row: CorpusRow) async throws(CorpusFailure) {
        let me = try await account(.me)
        let contents: [(CorpusPerson, JSONValue)] = [
            (.sam, ["msgtype": "m.location", "body": "Studio, 3rd floor", "geo_uri": "geo:51.5074,-0.1278"]),
            (.priya, ["msgtype": "m.text", "body": "let gap: CGFloat = 10\nlet margin: CGFloat = 11", "format": "org.matrix.custom.html", "formatted_body": "<pre><code class=\"language-swift\">let gap: CGFloat = 10\nlet margin: CGFloat = 11\n</code></pre>"]),
            (.bob, ["msgtype": "m.text", "body": .string("\(CorpusPerson.me.displayName): can you check the composer margins?"), "format": "org.matrix.custom.html", "formatted_body": .string("<a href=\"https://matrix.to/#/\(me.userID.rawValue)\">\(CorpusPerson.me.displayName)</a>: can you check the composer margins?"), "m.mentions": ["user_ids": [.string(me.userID.rawValue)]]]),
            (.alice, ["msgtype": "m.text", "body": "@room the review moves to 3 PM", "m.mentions": ["room": true]]),
            (.sam, ["msgtype": "m.text", "body": "🎉🎉🎉"]),
        ]
        for (person, content) in contents {
            expect(.decrypted(try await send(person, type: "m.room.message", content: content, in: room), in: room), for: row)
        }
        /* The lull: a real pause, so the next message's server time lies past the injected lull interval. */
        try? await Task.sleep(for: .seconds(3))
        _ = try await said(.alice, "Back from the break, let's continue", in: room, row: row)
    }

    /// Row 5: polls in Design Review: one open with Fabric's vote, one undisclosed, one ended.
    func seedPolls() async throws(CorpusFailure) {
        let room = try room(.designReview)
        let row = CorpusRow.polls
        func poll(_ question: String, kind: String, answers: [String]) -> JSONValue {
            [
                "m.text": [["body": .string(question)]],
                "m.poll": [
                    "kind": .string(kind), "max_selections": 1, "question": ["m.text": [["body": .string(question)]]],
                    "answers": .array(answers.enumerated().map { index, answer in ["m.id": .string("a\(index)"), "m.text": [["body": .string(answer)]]] }),
                ],
            ]
        }
        let open = try await send(.alice, type: "m.poll.start", content: poll("Which toolbar layout?", kind: "m.disclosed", answers: ["Compact", "Spacious", "Messages-like"]), in: room)
        expect(.decrypted(open, in: room), for: row)
        for (person, answer) in [(CorpusPerson.bob, "a2"), (.sam, "a2"), (.priya, "a0")] {
            _ = try await send(person, type: "m.poll.response", content: ["m.selections": [.string(answer)], "m.relates_to": ["rel_type": "m.reference", "event_id": .string(open.rawValue)]], in: room)
        }
        let vote = JSONObject(members: [
            .init(key: "m.selections", value: ["a2"]), .init(key: "m.relates_to", value: ["rel_type": "m.reference", "event_id": .string(open.rawValue)]),
        ])
        expect(.event(try await fabricSend(type: "m.poll.response", content: vote, in: room, witness: .alice), in: room), for: row)
        let undisclosed = try await send(.priya, type: "m.poll.start", content: poll("Lunch after the review?", kind: "m.undisclosed", answers: ["Yes", "No"]), in: room)
        expect(.decrypted(undisclosed, in: room), for: row)
        let ended = try await send(.bob, type: "m.poll.start", content: poll("Ship the sidebar this week?", kind: "m.disclosed", answers: ["Yes", "Next week"]), in: room)
        _ = try await send(.alice, type: "m.poll.response", content: ["m.selections": ["a0"], "m.relates_to": ["rel_type": "m.reference", "event_id": .string(ended.rawValue)]], in: room)
        let end = try await send(.bob, type: "m.poll.end", content: ["m.text": [["body": "The poll has ended"]], "m.relates_to": ["rel_type": "m.reference", "event_id": .string(ended.rawValue)]], in: room)
        expect(.decrypted(ended, in: room), for: row)
        expect(.decrypted(end, in: room), for: row)
    }

    /// Row 6: Weekend Climbing, an unencrypted group of four with a link preview served from a local fixture page.
    func seedWeekendClimbing() async throws(CorpusFailure) {
        let room = try await createRoom(.weekendClimbing, by: .sam, RoomOptions(name: "Weekend Climbing"), invite: [.me, .alice, .bob])
        for person in [CorpusPerson.alice, .bob] {
            try await join(person, room)
        }
        try await fabricJoin(room)
        let row = CorpusRow.weekendClimbing
        expect(.room(room, named: "Weekend Climbing"), for: row)
        expect(.unencrypted(room), for: row)
        let page = try await fixturePage()
        for (person, text) in [(CorpusPerson.sam, "Who's in for Saturday?"), (.alice, "Me! Indoor or outdoor?"), (.bob, "Outdoor if the weather holds")] {
            expect(.event(try await rawSend(person, in: room, content: ["msgtype": "m.text", "body": .string(text)]), in: room), for: row)
        }
        expect(.event(try await fabricSay("I'm in, I'll bring the rope", in: room, witness: .sam), in: room), for: row)
        expect(.event(try await fabricSay("Can someone drive?", in: room, witness: .sam), in: room), for: row)
        expect(.event(try await rawSend(.sam, in: room, content: ["msgtype": "m.text", "body": .string("Here's the crag guide: \(page)")]), in: room), for: row)
    }

    /// Row 7: Fabric Community, an unencrypted public room of 60 members with joins and leaves and the bot's notices.
    func seedCommunity() async throws(CorpusFailure) {
        let room = try await createRoom(.community, by: .alice, RoomOptions(name: "Fabric Community", topic: "Everything about Fabric", visibility: .publicRoom))
        for member in CorpusPerson.members + [.releaseBot] {
            try await join(member, room)
        }
        try await fabricJoin(room)
        for leaving in [CorpusPerson.member(59), .member(60)] {
            _ = try await raw(leaving, .post, "/_matrix/client/v3/rooms/\(CorpusRegistration.escaped(room.rawValue))/leave", [:])
        }
        let row = CorpusRow.community
        expect(.room(room, named: "Fabric Community"), for: row)
        expect(.members(room, atLeast: 60), for: row)
        for text in ["Fabric 1.4 is out", "Nightly build 2026-10-21 is ready", "Release notes are on the wiki"] {
            expect(.event(try await rawSend(.releaseBot, in: room, content: ["msgtype": "m.notice", "body": .string(text)]), in: room), for: row)
        }
        expect(.member(try await account(.releaseBot).userID, named: CorpusPerson.releaseBot.displayName, in: room), for: .accounts)
        expect(.event(try await rawSend(.member(7), in: room, content: ["msgtype": "m.text", "body": "Hi all, first time here"]), in: room), for: row)
    }

    /// Row 8: the space Fabric Team with its subspace Design, three joined rooms and one not joined, and twelve further
    /// small spaces.
    func seedSpaces() async throws(CorpusFailure) {
        let row = CorpusRow.spaces
        let server = instance.serverName
        let team = try await createRoom(.fabricTeam, by: .alice, RoomOptions(name: "Fabric Team", creationType: "m.space"), invite: [.me])
        let design = try await createRoom(.designSpace, by: .alice, RoomOptions(name: "Design", creationType: "m.space"), invite: [.me])
        var children: [RoomId] = [design]
        for (index, name) in ["Roadmap", "Standup", "Random"].enumerated() {
            children.append(try await createRoom(.spaceRoom(index), by: .alice, RoomOptions(name: name), invite: [.me]))
        }
        let hiring = try await createRoom(.notJoined, by: .alice, RoomOptions(name: "Hiring", visibility: .publicRoom))
        children.append(hiring)
        for child in children {
            try await state(.alice, in: team, type: "m.space.child", key: child.rawValue, content: ["via": [.string(server)]])
            expect(.spaceChild(space: team, child: child), for: row)
        }
        for room in [team] + children.filter({ $0 != hiring }) {
            try await fabricJoin(room)
        }
        expect(.room(team, named: "Fabric Team"), for: row)
        for index in 1...12 {
            let space = try await createRoom(.smallSpace(index), by: .sam, RoomOptions(name: "Space \(index)", creationType: "m.space"), invite: [.me])
            try await fabricJoin(space)
            expect(.room(space, named: "Space \(index)"), for: row)
        }
    }

    /// Row 9: invites from Sam to Book Club and from Mallory to Free Crypto, which has an avatar and a topic link.
    func seedInvites() async throws(CorpusFailure) {
        let book = try await createRoom(.bookClub, by: .sam, RoomOptions(name: "Book Club"), invite: [.me])
        let avatar = try await uploadPNG(.mallory, colour: [240, 200, 40])
        let crypto = try await createRoom(
            .freeCrypto, by: .mallory,
            RoomOptions(name: "Free Crypto", topic: "Claim yours at https://free-crypto.invalid", initialState: [["type": "m.room.avatar", "state_key": "", "content": ["url": .string(avatar)]]]),
            invite: [.me])
        expect(.invited(book), for: .invites)
        expect(.invited(crypto), for: .invites)
    }

    /// Row 10: Release Planning tagged low priority; six conversations tagged favourite, one of them a group.
    func seedTags() async throws(CorpusFailure) {
        let planning = try await createRoom(.releasePlanning, by: .alice, RoomOptions(name: "Release Planning"), invite: [.me])
        try await fabricJoin(planning)
        try await fabric.tag(planning, "m.lowpriority")
        expect(.tagged(planning, tag: "m.lowpriority"), for: .tags)
        var favourites = [try room(.aliceDirect), try room(.bobDirect), try room(.designReview), try room(.weekendClimbing)]
        for (index, person) in [CorpusPerson.sam, .releaseBot].enumerated() {
            let direct = try await createRoom(.favourite(index), by: person, RoomOptions(encryption: .encrypted, direct: .direct), invite: [.me])
            try await fabricJoin(direct)
            try await fabric.markDirect(direct, with: try await account(person).userID)
            favourites.append(direct)
        }
        for favourite in favourites {
            try await fabric.tag(favourite, "m.favourite")
            expect(.tagged(favourite, tag: "m.favourite"), for: .tags)
        }
    }

    /// Row 11: `m.recent_emoji` with five entries through Fabric's account-data writes, and an image pack of eight
    /// stickers enabled for every room (`m.image_pack.rooms`, the only account-level pack Fabric reads).
    func seedAccountData() async throws(CorpusFailure) {
        for emoji in ["😂", "❤️", "👍", "🎉", "👀"] {
            try await fabric.useEmoji(emoji)
        }
        expect(.accountData(type: "m.recent_emoji"), for: .accountData)
        let packRoom = try await createRoom(.favourite(9), by: .alice, RoomOptions(name: "Sticker Shelf"), invite: [.me])
        var images: [JSONObject.Member] = []
        for index in 1...8 {
            let url = try await uploadPNG(.alice, colour: [40 &+ index &* 25, 160, 220 &- index &* 15])
            images.append(.init(key: JSONKey("sticker\(index)"), value: ["url": .string(url), "body": .string("Sticker \(index)"), "info": ["w": 128, "h": 128, "mimetype": "image/png"]]))
        }
        try await state(.alice, in: packRoom, type: "m.room.image_pack", key: "shelf", content: ["pack": ["display_name": "Sticker Shelf", "usage": ["sticker"]], "images": .object(JSONObject(members: images))])
        try await fabricJoin(packRoom)
        try await fabric.enableImagePack(in: packRoom, stateKey: "shelf")
        expect(.accountData(type: "m.image_pack.rooms"), for: .accountData)
    }

    /// Row 12: Old Project, upgraded by Alice, so its tombstone names the replacement.
    func seedUpgrade() async throws(CorpusFailure) {
        let old = try await createRoom(.oldProject, by: .alice, RoomOptions(name: "Old Project"), invite: [.me])
        try await fabricJoin(old)
        _ = try await rawSend(.alice, in: old, content: ["msgtype": "m.text", "body": "Moving to the new room"])
        let answer = try await raw(.alice, .post, "/_matrix/client/v3/rooms/\(CorpusRegistration.escaped(old.rawValue))/upgrade", ["new_version": "11"])
        let replacement = try decoded("upgrade answer") { () throws(JSONDecodingError) in try answer.decode(RoomId.self, at: "replacement_room") }
        manifest.rooms[.oldProjectSuccessor] = replacement
        expect(.successor(of: old, is: replacement), for: .upgrade)
    }

    /// Row 13: Announcements, read-only for Fabric's user by power levels.
    func seedAnnouncements() async throws(CorpusFailure) {
        let room = try await createRoom(.announcements, by: .alice, RoomOptions(name: "Announcements", powerLevels: ["events_default": 50]), invite: [.me])
        try await fabricJoin(room)
        expect(.event(try await rawSend(.alice, in: room, content: ["msgtype": "m.text", "body": "The office is closed on Friday"]), in: room), for: .announcements)
        expect(.readOnly(room), for: .announcements)
    }

    /// Row 14: Knock Club, with the knock join rule, listed in the server's directory.
    func seedKnock() async throws(CorpusFailure) {
        let room = try await createRoom(
            .knockClub, by: .alice,
            RoomOptions(name: "Knock Club", topic: "Ask to join", visibility: .publicRoom, initialState: [["type": "m.room.join_rules", "state_key": "", "content": ["join_rule": "knock"]]]))
        expect(.listedInDirectory(room), for: .knock)
    }

    /// Row 15: a message in Design Review from a second Priya device that never shares its key with Fabric's device.
    func seedUndecryptable() async throws(CorpusFailure) {
        let room = try room(.designReview)
        let me = try await account(.me)
        let device = try await secondDevice(of: .priya)
        let answer = try await harness { () async throws(HarnessFailure) -> JSONView in
            try await device.syncOnce()
            return try await device.peer.send(
                "ext_sync_send_withheld",
                ["room": .string(room.rawValue), "count": 1, "user_id": .string(me.userID.rawValue), "device_id": .string(fabric.deviceIdentifier), "bodies": ["Did everyone get the invite?"]])
        }
        let event = try decoded("send_withheld answer") { () throws(JSONDecodingError) -> EventId in
            guard let first = try answer.member("sent").elements().first else {
                throw JSONDecodingError(.missingKey("sent"))
            }
            return try first.decode(EventId.self, at: "event_id")
        }
        expect(.undecryptable(event, in: room), for: .undecryptable)
    }

    /// Row 16: the encrypted DM with Priya; Priya verified, then her identity reset, and a send the trust policy
    /// blocks.
    func seedPriyaDirect() async throws(CorpusFailure) {
        let priya = try await account(.priya)
        let room = try await createRoom(.priyaDirect, by: .priya, RoomOptions(encryption: .encrypted, direct: .direct), invite: [.me])
        try await fabricJoin(room)
        try await fabric.markDirect(room, with: priya.userID)
        try await sync(.priya)
        expect(.room(room, named: CorpusPerson.priya.displayName), for: .priyaDirect)
        _ = try await play([.them("Hi! Quick question about the details panel"), .mine("Sure, go ahead")], in: room, them: .priya, row: .priyaDirect)
        _ = try await verify(.priya)
        try await resetIdentity(of: .priya)
        /* The send below fails only once Fabric knows of the reset; sent earlier, it would go out to the old identity. */
        try await fabric.waitForChangedIdentity(of: priya.userID)
        expect(.verifiedThenChanged(priya.userID), for: .priyaDirect)
        try await fabric.send(type: "m.room.message", content: JSONObject(members: [.init(key: "msgtype", value: "m.text"), .init(key: "body", value: "Did you get a new phone?")]), in: room)
        expect(.failedSend(room), for: .priyaDirect)
    }

    /// Row 20: the large account of 3,000 rooms (W13.1's template), which the scene opens as its own server and
    /// account; the corpus records what it must hold.
    func seedLargeAccount() async throws(CorpusFailure) {
        expect(.producible(.largeAccountList), for: .largeAccount)
    }

    // MARK: - Helpers

    /// One line of a two-person script.
    enum ScriptLine {
        /// The other person says it.
        case them(String)
        /// Fabric says it.
        case mine(String)
        /// The other person sends a photo with this name.
        case photo(String)
    }

    /// Plays `script` in the encrypted `room` between Fabric and `them`, expecting each message decrypted (theirs) or
    /// stored (Fabric's) for `row`; returns the last own message.
    func play(_ script: [ScriptLine], in room: RoomId, them: CorpusPerson, row: CorpusRow) async throws(CorpusFailure) -> EventId? {
        var lastOwn: EventId?
        for line in script {
            switch line {
            case .them(let text):
                expect(.decrypted(try await say(them, text, in: room), in: room), for: row)
            case .mine(let text):
                let own = try await fabricSay(text, in: room, witness: them)
                expect(.event(own, in: room), for: row)
                lastOwn = own
            case .photo(let name):
                expect(.decrypted(try await sendMedia(them, CorpusMedia(kind: "image", name: name, encryption: .encrypted), in: room), in: room), for: row)
            }
        }
        return lastOwn
    }

    /// `person` says `text` in the encrypted `room`; the message is expected decrypted for `row`.
    func said(_ person: CorpusPerson, _ text: String, in room: RoomId, row: CorpusRow) async throws(CorpusFailure) -> EventId {
        let event = try await say(person, text, in: room)
        expect(.decrypted(event, in: room), for: row)
        return event
    }

    /// `person` reacts to `event` with `key`.
    func react(_ person: CorpusPerson, to event: EventId, _ key: String, in room: RoomId) async throws(CorpusFailure) -> EventId {
        try await send(person, type: "m.reaction", content: ["m.relates_to": ["rel_type": "m.annotation", "event_id": .string(event.rawValue), "key": .string(key)]], in: room)
    }

    /// A PNG of `colour` uploaded by `person`, its content URI.
    func uploadPNG(_ person: CorpusPerson, colour: [Int]) async throws(CorpusFailure) -> String {
        let peer = try await peer(person)
        let answer = try await harness { () async throws(HarnessFailure) -> JSONView in
            try await peer.peer.send("ext_design_upload_png", ["width": 128, "height": 128, "colour": .array(colour.map { .number(JSONNumber($0)) })])
        }
        return try decoded("upload answer") { () throws(JSONDecodingError) in try answer.decode(String.self, at: "url") }
    }

    /// The link preview fixture page (an OpenGraph page with an image) served on 127.0.0.1, its URL.
    func fixturePage() async throws(CorpusFailure) -> String {
        let folder = try await harness { () async throws(HarnessFailure) -> URL in try await HarnessPool.shared.allocateDirectory(suite: "design-fixture") }
        let peer = try await peer(.sam)
        _ = try await harness { () async throws(HarnessFailure) -> JSONView in
            try await peer.peer.send("ext_design_write_png", ["path": .string(folder.appending(path: "crag.png").path(percentEncoded: false)), "width": 600, "height": 315])
        }
        let server = try await CorpusFixtureServer.serve(folder)
        fixtureServers.append(server)
        processes.append(StartedProcess(name: "fixture-http", processIdentifier: server.process.processIdentifier))
        let html = """
            <html><head><meta property="og:title" content="Crag Guide: Stanage Edge"><meta property="og:description" content="Routes, grades and parking for a weekend at the edge."><meta property="og:image" content="\(server.url("crag.png"))"></head><body>Crag guide</body></html>
            """
        do {
            try Data(html.utf8).write(to: folder.appending(path: "crag.html"))
        } catch {
            throw .harness(.fileSystem(operation: "write", path: folder.path, reason: "\(error)"))
        }
        return server.url("crag.html")
    }
}
