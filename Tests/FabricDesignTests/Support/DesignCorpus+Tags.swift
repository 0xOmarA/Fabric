import AppKit
import FabricAPI
import FabricAppRole
import FabricCore
import FabricJSON
import FabricPresentation
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestHarness
import FabricTestServer
import FabricUI
import Foundation

/// Row 10 (DESIGN.md 5.2): six favourites in `m.favourite` order, one of them a group conversation, pinned through the
/// window's room actions; "Release Planning" moved to Low Priority the same way; the user tag `u.Projects` on two rooms,
/// written by Noor's corpus device (no Fabric action for a user tag exists until W14.3's `RoomActions.setTag`,
/// `RowPart.userTagThroughFabric`); and a draft in Fabric Community, typed into the composer, which saves it to its
/// `DraftStoring` two seconds of clock later. Each tag reaches Fabric's store as a server's would: the world's model
/// answers the tags API as tuwunel does (`TagRoutes.swift`), writing the room's `m.tag` account data, which comes back in
/// `/sync`; each step settles until Fabric's store holds the tag.
extension DesignCorpus {
    /// The favourites' names, in `m.favourite` order; the group conversation, Ava's with Ben and Maya, has no name and
    /// comes fourth.
    nonisolated static let favouriteNames = ["Roadmap", "Weekly Sync", "Launch Checklist", nil, "Support Rota", "Brand Assets"]

    /// The group conversation's name as the list draws it: its other members, by their names.
    nonisolated static let groupName = "Ava Chen, Ben Ortiz, and Maya Lindqvist"

    /// The rooms the user tag `u.Projects` lists.
    nonisolated static let projectNames = ["Website Refresh", "Mobile App"]

    /// The user tag of row 10.
    static let projectsTag = "u.Projects"

    /// The text of the Fabric Community draft.
    static let communityDraft = "Will the 1.5 notes cover the new sidebar?"

    /// How long after its last change the composer saves a draft (ES 1.8.6 rule 8), which the corpus lets pass on the
    /// clock.
    static let draftSaveDelay = Duration.seconds(2)

    /// Row 10's steps: its rooms on Monday afternoon, the tags on Tuesday morning, the draft on Wednesday.
    func tagSteps() -> [CorpusStep] {
        let setUp = action(at: CorpusTime.monday(hour: 16, minute: 20)) { corpus in
            let noor: JSONValue = [.string(CorpusPerson.noor.userID)]
            for (index, name) in Self.favouriteNames.enumerated() {
                let room: RoomId
                if let name {
                    room = try await corpus.createRoom(by: .ava, ["name": .string(name), "invite": noor])
                } else {
                    room = try await corpus.createRoom(by: .ava, ["invite": [.string(CorpusPerson.noor.userID), .string(CorpusPerson.ben.userID), .string(CorpusPerson.maya.userID)]])
                    try await corpus.setDisplayName(of: .ava, in: room)
                    for person in [CorpusPerson.ben, .maya] {
                        let member = try await corpus.peer(person)
                        try await member.sync()
                        try await member.join(room)
                        try await corpus.setDisplayName(of: person, in: room)
                    }
                }
                corpus.manifest.rooms[.favourite(index)] = room
                try await corpus.noorAccepts(room, named: false)
                if name == nil {
                    for person in [CorpusPerson.ava, .ben, .maya] {
                        try await corpus.markDirect(room, with: person)
                    }
                    corpus.manifest.expect(.direct(room), for: .tags)
                }
            }
            let release = try await corpus.createRoom(by: .ava, ["name": "Release Planning", "invite": noor])
            corpus.manifest.rooms[.releasePlanning] = release
            try await corpus.noorAccepts(release, named: false)
            for (index, name) in Self.projectNames.enumerated() {
                let room = try await corpus.createRoom(by: .maya, ["name": .string(name), "invite": noor])
                corpus.manifest.rooms[.project(index)] = room
                try await corpus.noorAccepts(room, named: false)
            }
        }
        let pins = action(at: CorpusTime.tuesday(hour: 9, minute: 0)) { corpus in
            for index in Self.favouriteNames.indices {
                let room = try corpus.room(.favourite(index))
                let order = try TagOrder(try JSONNumber("0.\(index + 1)"))
                try await corpus.session.actions.pin(room, order: order)
                let tagged = CorpusExpectation.tagged(room, tag: TagName.favourite.wireValue, order: "0.\(index + 1)")
                try await corpus.settleTag(tagged)
                corpus.manifest.expect(tagged, for: .tags)
            }
            corpus.manifest.made(.favourites)
        }
        let lowPriority = action(at: CorpusTime.tuesday(hour: 9, minute: 10)) { corpus in
            let room = try corpus.room(.releasePlanning)
            try await corpus.session.actions.moveToLowPriority(room)
            let tagged = CorpusExpectation.tagged(room, tag: TagName.lowPriority.wireValue, order: nil)
            try await corpus.settleTag(tagged)
            corpus.manifest.expect(tagged, for: .tags)
            corpus.manifest.made(.lowPriority)
        }
        let projects = action(at: CorpusTime.tuesday(hour: 9, minute: 20)) { corpus in
            for index in Self.projectNames.indices {
                let room = try corpus.room(.project(index))
                try await corpus.noorDeviceTags(room, with: Self.projectsTag, order: "0.5")
                corpus.manifest.expect(.tagged(room, tag: Self.projectsTag, order: "0.5"), for: .tags)
            }
            corpus.manifest.made(.userTag)
        }
        let draft = action(at: CorpusTime.wednesday(hour: 9, minute: 0)) { corpus in
            try await corpus.typeDraft(Self.communityDraft, in: try corpus.room(.community))
        }
        return [setUp, pins, lowPriority, projects, draft]
    }

    /// Settles until Fabric's store holds `tagged` (a `.tagged` expectation): the world's model answered the write with
    /// the room's `m.tag` account data and woke Noor's parked `/sync`, which carried it to Fabric.
    func settleTag(_ tagged: CorpusExpectation) async throws {
        let readers = session.surface.readers
        let user = session.surface.account.userId
        try await scene.settle("\(tagged) in Fabric's store", untilAsync: {
            (try? await readers.read { snapshot throws(StoreFailure) -> Bool in
                try CorpusPresence.holds(tagged, account: user, in: snapshot)
            }.value) ?? false
        })
    }

    /// Noor's corpus device tags `room` with `tag` at `order` (none when nil) through the tags API, and the corpus
    /// settles until Fabric's store holds the tag.
    func noorDeviceTags(_ room: RoomId, with tag: String, order: String?) async throws {
        let noor = try user(.noor)
        let content = try order.map { [JSONObject.Member(key: "order", value: .number(try JSONNumber($0)))] } ?? []
        _ = try await request(
            scene.noorAccount, on: scene.worlds.org, .put, "user/\(Self.segment(noor.rawValue))/rooms/\(Self.segment(room.rawValue))/tags/\(Self.segment(tag))",
            body: .object(JSONObject(members: content)))
        try await settleTag(.tagged(room, tag: tag, order: order))
    }

    /// Opens `room` in the window and types `text` into its composer, moves the clock past the composer's draft delay
    /// and settles until its `DraftStoring` holds the draft. A render opens the room it shows afterwards.
    func typeDraft(_ text: String, in room: RoomId) async throws {
        await scene.show(room, in: session)
        guard case .room(_, _, let composer) = session.shown else {
            throw CorpusFailure.fabric("the window shows no composer for \(room.rawValue)")
        }
        composer.textView.insertText(text, replacementRange: NSRange(location: 0, length: 0))
        /* The composer's save waits on the clock from the change: rest first, so its wait is armed before the clock
           moves past it. */
        await scene.rest()
        await scene.advance(by: Self.draftSaveDelay)
        guard let drafts = scene.drafts else {
            throw CorpusFailure.fabric("the app has no draft store")
        }
        let key = TimelineKey(account: session.surface.key, room: room, thread: .main)
        try await scene.settle("the draft of \(room.rawValue) saved") {
            if case .saved = (try? await drafts.draft(for: key).read) ?? .none { true } else { false }
        }
        manifest.expect(.draft(room), for: .tags)
        manifest.made(.communityDraft)
    }
}
