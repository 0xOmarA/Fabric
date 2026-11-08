import FabricAPI
import FabricAppRole
import FabricCore
import FabricJSON
import FabricNotify
import FabricTestHarness
import FabricTestServer
import FabricUI
import Foundation

/// The corpus's photos, files, stickers and previews (DESIGN.md 5.2 rows 1, 2, 4, 6, 8, 9 and 11), and the account
/// settings Fabric makes of its own (row 7's Hide Alerts, row 11's recent emoji): each file is hosted on its sender's
/// world (`DesignMedia`), encrypted with a key of the corpus's own where the room is encrypted, and named by the event
/// the person's peer sends, so Fabric downloads, decrypts and draws it through its production media paths.
extension DesignCorpus {
    /// The people with photos (half the cast; the rest get monograms).
    static let photographed: Set<CorpusPerson> = [.ava, .maya, .priya, .alice, .chloe, .elodie]

    /// Gives `person` a profile photo on their world when they are one of the photographed: a 96-pixel picture of
    /// shapes; `setDisplayName(of:in:)` names it in each room's member event, as a profile change does.
    func givePhoto(to person: CorpusPerson, on world: DesignWorld, as account: ModelAccount) {
        guard Self.photographed.contains(person) else {
            return
        }
        let url = world.routes.media.host(
            CorpusFile.photo(seed: person.hashSeed, width: 96, height: 96).bytes(), contentType: "image/png", fileName: "\(person.localpart).png")
        world.routes.setAvatar(of: account.userId, to: url)
        avatars[person] = url
        record(url, as: .avatar(person))
    }

    /// Records the media at `uri` in the manifest as `media`, so a render's test can name the read it expects.
    func record(_ uri: String, as media: CorpusMedia) {
        manifest.media[media] = CorpusMediaID(uri: uri)
    }

    /// The content of an event of `msgtype` that carries `file` as `name`, hosted on `person`'s world and encrypted
    /// when `encrypted`, recorded in the manifest as `media`: the body, the file name, the info (type, size, and pixels
    /// or duration) and `url` or `file`.
    func fileContent(
        _ file: CorpusFile, named name: String, msgtype: String, from person: CorpusPerson, encrypted: Bool, as media: CorpusMedia
    ) throws -> JSONValue {
        fileSeed += 1
        let hosted = try HostedCorpusFile.host(file, named: name, on: try world(of: person).routes.media, encrypted: encrypted, seed: fileSeed)
        record(hosted.uri, as: media)
        var info: [JSONObject.Member] = [
            JSONObject.Member(key: "mimetype", value: .string(file.mimeType)), JSONObject.Member(key: "size", value: .number(JSONNumber(hosted.size))),
        ]
        if let pixels = file.pixelSize {
            info += [JSONObject.Member(key: "w", value: .number(JSONNumber(pixels.width))), JSONObject.Member(key: "h", value: .number(JSONNumber(pixels.height)))]
        }
        if case .audio = file {
            info.append(JSONObject.Member(key: "duration", value: 1_000))
        }
        return .object(
            JSONObject(members: [
                JSONObject.Member(key: "msgtype", value: .string(msgtype)), JSONObject.Member(key: "body", value: .string(name)),
                JSONObject.Member(key: "filename", value: .string(name)), JSONObject.Member(key: "info", value: .object(JSONObject(members: info))),
                hosted.location,
            ]))
    }

    /// A step in which `person` sends `file` as `name` into Design Review at `instant`, recorded as `media`, expected
    /// decrypted and kept under `key`.
    func designReviewFile(
        _ file: CorpusFile, named name: String, msgtype: String, from person: CorpusPerson, at instant: Duration, as media: CorpusMedia,
        key: String? = nil
    ) -> CorpusStep {
        action(at: instant) { corpus in
            let room = try corpus.room(.designReview)
            let content = try corpus.fileContent(file, named: name, msgtype: msgtype, from: person, encrypted: true, as: media)
            let event = try await corpus.peerSends(content, type: "m.room.message", from: person, in: room)
            corpus.manifest.mediaEvents[media] = event
            if let key {
                corpus.events[key] = event
            }
            corpus.manifest.expect(.decrypted(event, in: room), for: .designReview)
            switch media {
            case .designReviewPhoto: corpus.manifest.made(.designReviewPhotos)
            case .designReviewPDF: corpus.manifest.made(.designReviewPDF)
            case .designReviewAudio: corpus.manifest.made(.designReviewAudio)
            case .avatar, .alicePhoto, .benImage, .sentSticker: break
            }
        }
    }

    /// Row 4's files: Maya's three photos within 60 s and Priya's seven within 60 s (two stacks), Chloé's PDF, Bob's
    /// audio note, and Ben's image with its file name, on which Noor reacts through the window's reaction action.
    func designReviewFileSteps() -> [CorpusStep] {
        var steps: [CorpusStep] = []
        for index in 0..<3 {
            steps.append(
                designReviewFile(
                    .photo(seed: 10 + index, width: 640, height: 480), named: "board-\(index + 1).png", msgtype: "m.image", from: .maya,
                    at: CorpusTime.tuesday(hour: 12, minute: 5, second: index * 20), as: .designReviewPhoto(index)))
        }
        for index in 0..<7 {
            steps.append(
                designReviewFile(
                    .photo(seed: 20 + index, width: 480, height: 640), named: "sketch-\(index + 1).png", msgtype: "m.image", from: .priya,
                    at: CorpusTime.tuesday(hour: 12, minute: 30, second: index * 8), as: .designReviewPhoto(3 + index)))
        }
        steps.append(
            designReviewFile(.pdf(seed: 3), named: "header-spec.pdf", msgtype: "m.file", from: .chloe, at: CorpusTime.tuesday(hour: 13, minute: 0), as: .designReviewPDF))
        steps.append(
            designReviewFile(.audio, named: "voice-note.wav", msgtype: "m.audio", from: .bob, at: CorpusTime.tuesday(hour: 13, minute: 5), as: .designReviewAudio))
        steps.append(
            designReviewFile(
                .photo(seed: 4, width: 640, height: 400), named: "header-capsules.png", msgtype: "m.image", from: .ben,
                at: CorpusTime.wednesday(hour: 9, minute: 30), as: .benImage, key: "ben-image"))
        steps.append(
            action(at: CorpusTime.wednesday(hour: 9, minute: 32)) { corpus in
                let room = try corpus.room(.designReview)
                let image = try corpus.event("ben-image")
                try await corpus.noorReacts(to: image, in: room, with: "👍")
                corpus.manifest.expect(.reactions(on: image, count: 1), for: .designReview)
                corpus.manifest.made(.designReviewBenImage)
            })
        return steps
    }

    /// Noor reacts to `event` with `key` through the window's reaction action, and the corpus settles until the world
    /// holds the reaction.
    func noorReacts(to event: EventId, in room: RoomId, with key: String) async throws {
        let model = scene.worlds.org.model
        let noor = CorpusPerson.noor.userID
        let before = model.timeline(of: room).count { $0.sender == noor }
        try await session.actions.react(to: event, in: room, with: key)
        try await scene.settle("Noor's \(key) on the world") { model.timeline(of: room).count { $0.sender == noor } > before }
    }

    /// Row 2's photo: Alice's picture from lunch, Tuesday afternoon.
    func aliceDirectPhotoStep() -> CorpusStep {
        action(at: CorpusTime.tuesday(hour: 13, minute: 14)) { corpus in
            let room = try corpus.room(.aliceDirect)
            let content = try corpus.fileContent(
                .photo(seed: 2, width: 640, height: 480), named: "lunch.png", msgtype: "m.image", from: .alice, encrypted: true, as: .alicePhoto)
            let event = try await corpus.peerSends(content, type: "m.room.message", from: .alice, in: room)
            corpus.manifest.mediaEvents[.alicePhoto] = event
            corpus.manifest.expect(.decrypted(event, in: room), for: .aliceDirect)
            corpus.manifest.made(.alicePhoto)
        }
    }

    /// Row 6's link with its preview: Ben's link to the glass board, whose page the world previews with a title, a
    /// description and an image.
    func glassPreviewStep() -> CorpusStep {
        action(at: CorpusTime.wednesday(hour: 8, minute: 46)) { corpus in
            let room = try corpus.room(.glassExperiments)
            let world = corpus.scene.worlds.org
            let image = world.routes.media.host(
                CorpusFile.photo(seed: 6, width: 600, height: 315).bytes(), contentType: "image/png", fileName: "glass-board.png")
            let url = "https://example.org/design/glass-board"
            world.routes.preview(url, as: [
                "og:title": "Glass board", "og:description": "Regular and clear glass over photos and fields", "og:image": .string(image),
                "og:image:width": 600, "og:image:height": 315, "og:image:type": "image/png", "matrix:image:size": .number(JSONNumber(CorpusFile.photo(seed: 6, width: 600, height: 315).bytes().count)),
            ])
            let event = try await corpus.peerSends("The glass board: \(url)", from: .ben, in: room)
            corpus.manifest.expect(.event(event, in: room), for: .glassExperiments)
            corpus.manifest.made(.glassPreview)
        }
    }

    /// Row 7's Hide Alerts: Noor hides Fabric Community's alerts through her account's notification backend, the one
    /// the conversation menu's Hide Alerts calls, and the corpus settles until Fabric's store reads them hidden.
    func hideCommunityAlertsStep() -> CorpusStep {
        action(at: CorpusTime.tuesday(hour: 12, minute: 25)) { corpus in
            let room = try corpus.room(.community)
            let backend = corpus.session.surface.notifications
            guard case .applied = await backend.apply(.mute, to: room) else {
                throw CorpusFailure.world("Hide Alerts was not applied")
            }
            try await corpus.publishPushRules(of: .noor)
            try await corpus.scene.settle("Fabric Community's alerts hidden in Noor's store") {
                (try? await backend.state(of: room).alertsHidden) ?? false
            }
            corpus.manifest.expect(.alertsHidden(room), for: .community)
            corpus.manifest.made(.communityAlertsHidden)
        }
    }

    /// Publishes `person`'s push rules, as the push-rule API left them on their world, as their `m.push_rules` account
    /// data, which `/sync` then carries: what a server does after each push-rule write (the push-rule routes cannot
    /// write the model's account data themselves). The corpus settles until the world's push-rule write is answered
    /// before it publishes.
    func publishPushRules(of person: CorpusPerson) async throws {
        let world = try world(of: person)
        let user = try user(person)
        let writes = RequestPattern(.put, pathPrefix: "/_matrix/client/v3/pushrules/")
        try await scene.settle("\(person)'s push-rule write answered on the world") {
            world.server.exchanges(matching: writes).contains { exchange in
                if case .answered = exchange.disposition { true } else { false }
            }
        }
        _ = try await request(
            try account(person), on: world, .put, "user/\(Self.segment(user.rawValue))/account_data/m.push_rules", body: world.routes.currentPushRules(of: user))
    }

    /// Row 11's recent emoji: Noor reacts to Maya's message about the gutters with five emoji, which her send path
    /// records in `m.recent_emoji`.
    func recentEmojiSteps() -> [CorpusStep] {
        let emoji = ["🎉", "❤️", "👀", "😂", "👍"]
        var steps = emoji.enumerated().map { index, key in
            action(at: CorpusTime.tuesday(hour: 16, minute: 44, second: index * 10)) { corpus in
                try await corpus.noorReacts(to: try corpus.event("maya-gutters"), in: try corpus.room(.designReview), with: key)
            }
        }
        steps.append(
            action(at: CorpusTime.tuesday(hour: 16, minute: 46)) { corpus in
                corpus.manifest.expect(.recentEmoji(count: emoji.count), for: .accountData)
                corpus.manifest.made(.recentEmoji)
            })
        return steps
    }

    /// Row 11's sticker: Ava sends the pack's first sticker into Design Review.
    func stickerStep() -> CorpusStep {
        action(at: CorpusTime.tuesday(hour: 16, minute: 50)) { corpus in
            let room = try corpus.room(.designReview)
            guard let sticker = corpus.stickers.first else {
                throw CorpusFailure.world("the pack has no stickers")
            }
            corpus.record(sticker, as: .sentSticker)
            let event = try await corpus.peerSends(
                [
                    "body": "Sticker 1", "url": .string(sticker),
                    "info": ["w": 128, "h": 128, "mimetype": "image/png", "size": .number(JSONNumber(CorpusFile.sticker(seed: 1).bytes().count))],
                ], type: "m.sticker", from: .ava, in: room)
            corpus.manifest.mediaEvents[.sentSticker] = event
            corpus.manifest.expect(.decrypted(event, in: room), for: .accountData)
            corpus.manifest.made(.packSticker)
        }
    }

    /// The pack's eight stickers, hosted on `example.org`; their URIs.
    func hostStickers() -> [String] {
        let media = scene.worlds.org.routes.media
        stickers = (1...8).map { number in
            media.host(CorpusFile.sticker(seed: number).bytes(), contentType: "image/png", fileName: "sticker-\(number).png")
        }
        return stickers
    }

    /// A photo for a room (`m.room.avatar`), hosted on `example.org`; its URI.
    func roomPhoto(seed: Int, named name: String) -> String {
        scene.worlds.org.routes.media.host(CorpusFile.photo(seed: seed, width: 96, height: 96).bytes(), contentType: "image/png", fileName: name)
    }
}

extension CorpusPerson {
    /// A seed for the person's photo, stable across runs.
    var hashSeed: Int {
        localpart.unicodeScalars.reduce(0) { ($0 * 31 + Int($1.value)) % 1_000 }
    }
}
