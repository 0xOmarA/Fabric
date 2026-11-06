import FabricAPI
import FabricCore
@testable import FabricHostKit
import FabricNotify
import FabricTestDoubles
import FabricTestScratchTesting
import FabricTestServer
import Foundation
import Testing

/// What an owner posts for a message mix, in either role (PN 1.7, 1.8; PN-S1, PN-S2; C1, C4), on the in-process
/// `HostRig`: the presenter boundary of the root's one shared center, read after a settle, against the messages the
/// rig's peers sent. The keyword rule and the muted room are the account's `m.push_rules`, written before the sign-in,
/// so they are part of the first sync.
@Suite(.scratchDirectory)
struct PostingSystemTests {
    /// PN-S1: an app alone owns the account; bob sends a message in a muted room, then a plain message, an encrypted
    /// one, an intentional mention and a keyword message: each of the four is posted once (one identifier, one add, by
    /// the app), the mention and the keyword as highlights, and the muted room's message, decided before the others
    /// were sent, is never posted.
    @Test func appOwnerPostsThePlainEncryptedMentionAndKeywordMessagesOnceAndNothingOfTheMutedRoom() async throws {
        try await HostRig.with(named: "s1-mix") { rig in
            // Arrange
            let mix = try await RigPostingMix.prepare(in: rig, role: .app)

            // Act
            let run = try await mix.send(tag: "s1")

            // Assert
            #expect(run.mutedDecided)
            #expect(run.posted.count == 4)
            #expect(run.posted.values.allSatisfy { $0.count == 1 })
            #expect(run.posted.allAdds.identifiers.count == 4)
            #expect(run.posted.allAdds.allSatisfy { $0.presenter.hasPrefix("app") })
            #expect(run.mutedAdds == 0)
            #expect(run.posted[run.texts.mention]?.first?.request.relevance == .highlight)
            #expect(run.posted[run.texts.keyword]?.first?.request.relevance == .highlight)
            #expect(run.posted[run.texts.plain]?.first?.request.relevance != .highlight)
        }
    }

    /// PN-S2: the same mix with only an agent owning the account (no app ever runs) gives the same notifications as with
    /// only an app: for each message one notification with the same category, relevance and identifier count, posted
    /// by the agent, a highlight sounding, and nothing for the muted room.
    @Test func agentAlonePostsTheSameNotificationsAsTheAppAlone() async throws {
        // Arrange
        let appShapes = try await HostRig.with(named: "s2-app") { rig in
            let mix = try await RigPostingMix.prepare(in: rig, role: .app)
            return try await mix.send(tag: "s2").shapes
        }

        // Act
        let agentRun = try await HostRig.with(named: "s2-agent") { rig in
            let mix = try await RigPostingMix.prepare(in: rig, role: .agent)
            let run = try await mix.send(tag: "s2")
            return AgentMixRun(
                shapes: run.shapes, mutedAdds: run.mutedAdds, presenters: Set(run.posted.allAdds.map(\.presenter)),
                highlightSounded: ((run.posted[run.texts.mention] ?? []) + (run.posted[run.texts.keyword] ?? [])).contains(where: \.sounds),
                roles: rig.memberRoles)
        }

        // Assert
        #expect(agentRun.shapes == appShapes)
        #expect(agentRun.shapes.count == 4)
        #expect(agentRun.mutedAdds == 0)
        #expect(agentRun.presenters.allSatisfy { $0.hasPrefix("agent") })
        #expect(agentRun.highlightSounded)
        #expect(agentRun.roles == [.agent])
    }
}

/// The causal chains behind PN 4.3's latency rows (event to `presenter.add`, receipt from another device to
/// `presenter.remove`; BB 11) on the in-process `HostRig`: each happens in the reconciler pass after the commit that
/// applied it, with exactly one sync response between the peer's request and the change and no timer but the
/// reconciler's coalescing.
@Suite(.scratchDirectory)
struct PresentationChainSystemTests {
    /// The reconciler's coalescing of ledger commits as PN 1.8 states it, 50 ms (`PresentationReconciler.coalescing`).
    static let coalescing = Duration.milliseconds(50)

    /// An app owns the account and its direct room with bob, its long poll parked: bob's message reaches it in one
    /// `/sync` response, and once the clocks move by the reconciler's coalescing (and nothing more) it is added; before
    /// that it is not. Then the account's other device reads it: one `/sync` response carries the receipt, and after the
    /// coalescing again the notification is removed, by the app.
    @Test func messageIsAddedAndItsReceiptRemovesItEachInThePassAfterOneSyncResponse() async throws {
        try await HostRig.with(named: "latency-chain") { rig in
            // Arrange
            let catchUp = try await CatchUpRig.make(in: rig, role: .app)
            let room = try await catchUp.pairRooms(1)[0]
            try await catchUp.settlePresented()
            let syncs = RigSyncStall(catchUp: catchUp)
            let answeredBefore = syncs.syncs.filter(\.finished).count

            // Act
            let event = try await catchUp.bob.send(text: "chain-add", in: room)
            try await rig.time.settle()
            let addedBeforeTheCoalescing = try rig.center.eventAdds(containing: "chain-add").count
            try await rig.time.advance(by: PresentationChainSystemTests.coalescing)
            let added = try rig.center.eventAdds(containing: "chain-add")
            let answeredForTheAdd = syncs.syncs.filter(\.finished).count - answeredBefore
            try await catchUp.readElsewhere(event, in: room)
            try await rig.time.settle()
            let deliveredBeforeTheCoalescing = try rig.center.isDelivered(containing: "chain-add")
            try await rig.time.advance(by: PresentationChainSystemTests.coalescing)
            let delivered = try rig.center.isDelivered(containing: "chain-add")
            let answeredForTheRemoval = syncs.syncs.filter(\.finished).count - answeredBefore - answeredForTheAdd
            let identifier = try #require(added.first?.request.identifier)

            // Assert
            #expect(addedBeforeTheCoalescing == 0)
            #expect(added.count == 1)
            #expect(answeredForTheAdd == 1)
            #expect(deliveredBeforeTheCoalescing)
            #expect(!delivered)
            #expect(answeredForTheRemoval == 1)
            #expect(try rig.center.removers(of: [identifier]) == ["app"])
        }
    }
}

/// What PN-S2's agent run observed.
private struct AgentMixRun: Sendable {
    /// The shapes of the mix's notifications.
    let shapes: Set<RigPostedShape>
    /// The adds for the muted room's message.
    let mutedAdds: Int
    /// The presenter labels that added any of the mix's notifications.
    let presenters: Set<String>
    /// Whether the mention's or the keyword's notification played a sound.
    let highlightSounded: Bool
    /// The roles of every member the rig launched.
    let roles: [HostRole]
}

/// PN-S1's message mix (PN 4.2) on a rig whose one member owns the account: a plain group room, an encrypted pair
/// room with bob, a keyword content rule and a muted group room.
struct RigPostingMix: Sendable {
    /// The account and its counterparts.
    let catchUp: CatchUpRig
    /// The plain group room.
    let plain: RoomId
    /// The encrypted room.
    let encrypted: RoomId
    /// The muted room.
    let muted: RoomId

    /// The keyword the content rule highlights.
    static let keyword = "kumquat"

    /// Launches a member in `role`, writes the keyword rule for a fresh user, signs the user in through the member and
    /// builds the rooms, muting one through the account's other device; returns once the rig settled.
    static func prepare(in rig: HostRig, role: HostRole) async throws -> RigPostingMix {
        IdleServer.answer(rig.server)
        let owner = try await rig.launch(role)
        let user = try rig.model.registerUser("mix")
        var rules = RigPushRules()
        rules.keyword(keyword)
        try await rules.write(for: user, on: rig.server)
        let catchUp = try await CatchUpRig.make(in: rig, signingIn: user, through: owner)
        let groups = try await catchUp.groupRooms(2)
        rules.mute(groups[1])
        try await rules.write(for: catchUp.otherAccount, on: rig.server)
        try await catchUp.bob.uploadKeys()
        let encrypted = try await catchUp.bob.createRoom(inviting: [catchUp.account.user.userId], encrypted: true)
        try await catchUp.otherDevice.join(encrypted)
        try await catchUp.bob.sync()
        try await catchUp.settlePresented()
        return RigPostingMix(catchUp: catchUp, plain: groups[0], encrypted: encrypted, muted: groups[1])
    }

    /// Sends the muted message and settles (its decision is committed), then the four notifying messages, and settles;
    /// returns what the center and the store hold for them.
    func send(tag: String) async throws -> MixRun {
        let texts = MixTexts(tag: tag)
        let bob = catchUp.bob
        let mutedEvent = try await bob.send(text: texts.muted, in: muted)
        try await catchUp.settlePresented()
        let mutedDecided = try await catchUp.owner.eventStates([mutedEvent], account: catchUp.account.key).map(\.placements) == [1]
        try await bob.send(text: texts.plain, in: plain)
        try await bob.send(text: texts.encrypted, in: encrypted)
        try await bob.send(mention: texts.mention, of: catchUp.account.user.userId, in: plain)
        try await bob.send(text: "\(texts.keyword) \(Self.keyword)", in: plain)
        try await catchUp.settlePresented()
        let center = catchUp.rig.center
        return MixRun(
            texts: texts, posted: try center.eventAdds(byText: texts.notifying), mutedAdds: try center.eventAdds(containing: texts.muted).count,
            mutedDecided: mutedDecided)
    }
}

/// The unique texts of one run of the mix.
struct MixTexts: Sendable {
    /// The muted room's message.
    let muted: String
    /// The plain message.
    let plain: String
    /// The encrypted message.
    let encrypted: String
    /// The mention.
    let mention: String
    /// The keyword message.
    let keyword: String

    /// Texts carrying `tag`.
    init(tag: String) {
        muted = "muted-\(tag)"
        plain = "plain-\(tag)"
        encrypted = "encrypted-\(tag)"
        mention = "mention-\(tag)"
        keyword = "keyword-\(tag)"
    }

    /// The four texts that must notify, in sending order.
    var notifying: [String] {
        [plain, encrypted, mention, keyword]
    }

    /// The role of each notifying text in the mix.
    var roles: [String: String] {
        [plain: "plain", encrypted: "encrypted", mention: "mention", keyword: "keyword"]
    }
}

/// What one run of the mix left.
struct MixRun: Sendable {
    /// The texts.
    let texts: MixTexts
    /// The event adds of each notifying text that has any.
    let posted: [String: [CenterAdd]]
    /// The adds of the muted room's message.
    let mutedAdds: Int
    /// Whether the owner had placed the muted message before the others were sent.
    let mutedDecided: Bool

    /// The run's notifications reduced to what both roles must agree on.
    var shapes: Set<RigPostedShape> {
        var shapes: Set<RigPostedShape> = []
        for (text, adds) in posted {
            for add in adds {
                shapes.insert(
                    RigPostedShape(
                        message: texts.roles[text] ?? text, category: add.request.category, relevance: add.request.relevance,
                        identifiers: adds.identifiers.count))
            }
        }
        return shapes
    }
}

/// One posted notification reduced to what both roles must agree on: which message, its category and relevance, and
/// how many identifiers it has.
struct RigPostedShape: Sendable, Hashable {
    /// The message's role in the mix (`plain`, `encrypted`, ...).
    let message: String
    /// The category.
    let category: NotificationCategory
    /// The relevance hint.
    let relevance: NotificationRelevanceScore
    /// How many notification identifiers the message has.
    let identifiers: Int
}
