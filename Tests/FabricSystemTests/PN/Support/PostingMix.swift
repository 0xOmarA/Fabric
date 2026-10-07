import FabricCore
import FabricJSON
import FabricNotify
import FabricTestDoubles
import FabricTestHarness
import Foundation

/// PN-S1's message mix (PN 4.2): a plain group room, an encrypted room, a mention, a keyword and a muted room, sent
/// by nio to an account a host of one role owns. The muted room and the keyword rule are configured at the server
/// before Fabric signs in, so the rules are part of the first sync and cannot race the messages.
struct PostingMix: Sendable {
    /// The account.
    let account: SystemAccount
    /// The sender.
    let bob: NioPeer
    /// The plain group room.
    let plain: RoomId
    /// The encrypted room.
    let encrypted: RoomId
    /// The muted room.
    let muted: RoomId
    /// The keyword the content rule highlights.
    static let keyword = "kumquat"

    /// Registers the user, prepares the rooms and rules, and signs the user in through `host`.
    static func prepare(_ scenario: SystemScenario, through host: SystemHost) async throws -> PostingMix {
        let user = try await scenario.registerUser("mix")
        let bob = try await scenario.peer("bob")
        let carol = try await scenario.registerUser("carol")
        let plain = try await scenario.groupRoom(named: "Plain", by: bob.account, members: [user, carol])
        let muted = try await scenario.groupRoom(named: "Muted", by: bob.account, members: [user, carol])
        try await PushRules.keyword(keyword, for: user, in: scenario)
        try await PushRules.mute(muted, for: user, in: scenario)
        let account = try await scenario.provision(user, through: host)
        let encrypted = try await scenario.sharedRoom(account, with: bob, encryption: .encrypted)
        try await bob.syncOnce()
        return PostingMix(account: account, bob: bob, plain: plain, encrypted: encrypted, muted: muted)
    }

    /// Sends the muted message first and waits until the owner placed it (its decision is committed), then the four
    /// notifying messages; returns the unique texts, the muted one first.
    func send(_ scenario: SystemScenario, through host: SystemHost, tag: String) async throws -> MixTexts {
        let texts = MixTexts(tag: tag)
        let mutedEvent = try await bob.sendText(texts.muted, to: muted)
        try await scenario.waitForPlaced([mutedEvent], account: account, through: host)
        try await bob.sendText(texts.plain, to: plain)
        try await bob.sendText(texts.encrypted, to: encrypted)
        try await bob.sendMention(texts.mention, of: account.user.userID, to: plain)
        try await bob.sendText("\(texts.keyword) \(Self.keyword)", to: plain)
        return texts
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
}

/// One posted notification reduced to what both roles must agree on whatever the batching: which message, its
/// category and relevance, and how many identifiers it has. Sounds, interruption levels and add counts are left out:
/// one sound per transaction (PN 1.7.4 step 9) and the silent sender-name update of a group-room message whose sender
/// was not known yet (PN 1.7.10, before or after the first add) depend on how the server batched the messages and when
/// the name lookup committed, which differ between two runs.
struct PostedShape: Sendable, Hashable {
    /// The message's role in the mix (`plain`, `encrypted`, ...).
    let message: String
    /// The category.
    let category: NotificationCategory
    /// The relevance hint.
    let relevance: NotificationRelevanceScore
    /// How many notification identifiers the message has.
    let identifiers: Int

    /// The shapes of the mix's notifications in `center`, one per notifying text.
    static func of(_ texts: MixTexts, in center: CenterRecords) throws -> Set<PostedShape> {
        let names = [texts.plain: "plain", texts.encrypted: "encrypted", texts.mention: "mention", texts.keyword: "keyword"]
        var shapes: Set<PostedShape> = []
        for (text, name) in names {
            let adds = try center.eventAdds(containing: text)
            for add in adds {
                shapes.insert(PostedShape(message: name, category: add.request.category, relevance: add.request.relevance, identifiers: adds.identifiers.count))
            }
        }
        return shapes
    }
}
