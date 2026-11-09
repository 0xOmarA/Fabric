import FabricAccount
import FabricAppRole
import FabricCore
import FabricE2EE
import FabricJSON
import FabricNotify
import FabricPresentation
import FabricStore
import FabricProtocol
import FabricRuntime
import FabricSync
import FabricTestHarness
import FabricTestServer
import FabricUI
import Foundation

/// Checks a corpus manifest against Fabric's store after sync (DESIGN.md 5.2: `designCorpusSeedsEveryListedState`
/// fails if any row is missing from Fabric's store, so a render can never pass on absent data). Every expectation is
/// read through the production read paths the surfaces use: room summaries (names, kinds, the send queue, successors),
/// room facts (encryption, Fabric's own membership, state) and the decrypted payload reader.
@MainActor
enum CorpusPresence {
    /// The expectations of each row that Fabric's store does not meet, empty when every row is present.
    static func unmet(_ manifest: CorpusManifest, in session: AccountSession, scene: DesignScene) async throws -> [CorpusRow: [CorpusExpectation]] {
        let worlds = scene.worlds
        let surface = session.surface
        let user = surface.account.userId
        var unmet: [CorpusRow: [CorpusExpectation]] = [:]
        for row in manifest.rows {
            for expectation in manifest.expectations[row] ?? [] {
                if case .account(let user) = expectation {
                    if await scene.ownedAccounts().contains(user) {
                        continue
                    }
                    unmet[row, default: []].append(expectation)
                    continue
                }
                if case .draft(let room) = expectation {
                    let key = DraftKey(account: surface.key, room: room, thread: .main)
                    if let drafts = scene.drafts, case .saved = try await drafts.draft(for: key) {
                        continue
                    }
                    unmet[row, default: []].append(expectation)
                    continue
                }
                if case .blockedSend(let room) = expectation {
                    let blocked = try await surface.echoes.echoes(in: room).contains { if case .blocked = $0.phase { true } else { false } }
                    if !blocked {
                        unmet[row, default: []].append(expectation)
                    }
                    continue
                }
                if case .ownDeviceUnverified = expectation {
                    let definition = SecurityDefinition(
                        device: OwnDevice(user: surface.account.userId, device: surface.account.deviceId, account: surface.key))
                    let identity = try await surface.readers.read { snapshot throws(StoreFailure) in
                        try definition.read(SecurityParameters(), in: snapshot).identity
                    }.value
                    if case .thisDeviceUnverified = identity {
                        continue
                    }
                    unmet[row, default: []].append(expectation)
                    continue
                }
                if case .typing(let typist, let room) = expectation {
                    if surface.ephemeral.snapshot().typing[room]?.contains(typist) != true {
                        unmet[row, default: []].append(expectation)
                    }
                    continue
                }
                if case .redacted(let event, _) = expectation {
                    if case .source(let text) = await session.actions.source(of: event), Self.isRedacted(text) {
                        continue
                    }
                    unmet[row, default: []].append(expectation)
                    continue
                }
                if case .listedInDirectory(let room) = expectation {
                    /* The directory is browsed, never synced (DESIGN.md 5.2): the world must list it for the render to read. */
                    if !worlds.org.routes.isListed(room) {
                        unmet[row, default: []].append(expectation)
                    }
                    continue
                }
                let holds = try await surface.readers.read { snapshot throws(StoreFailure) -> Bool in
                    try Self.holds(expectation, account: user, in: snapshot)
                }.value
                if !holds {
                    unmet[row, default: []].append(expectation)
                }
            }
        }
        return unmet
    }

    /// Whether a store expectation holds in `snapshot` of `account`'s store.
    nonisolated static func holds(_ expectation: CorpusExpectation, account: UserId, in snapshot: borrowing ReadTransaction) throws(StoreFailure)
        -> Bool
    {
        let facts = RoomFacts(account: account)
        switch expectation {
        case .room(let room, let name):
            guard case .summarised(let summary) = try RoomSummaryRead.summary(of: room, in: snapshot) else {
                return false
            }
            return Self.text(of: summary.displayName).contains(name)
        case .direct(let room):
            guard case .summarised(let summary) = try RoomSummaryRead.summary(of: room, in: snapshot) else {
                return false
            }
            return summary.directness == .direct
        case .encrypted(let room):
            if case .encrypted = try facts.encryption(of: room, in: snapshot) { return true }
            return false
        case .unencrypted(let room):
            if case .unencrypted = try facts.encryption(of: room, in: snapshot) { return true }
            return false
        case .event(let event, _):
            if case .interned = try snapshot.lookup(event) { return true }
            return false
        case .decrypted(let event, _):
            guard case .interned(let reference) = try snapshot.lookup(event) else {
                return false
            }
            if case .decrypted = try DecryptedPayloadReader().read(reference.nid, in: snapshot) { return true }
            return false
        case .member(let user, let name, let room):
            guard case .named(let text) = try RoomSummaryRead.memberName(of: user, in: room, snapshot: snapshot) else {
                return false
            }
            return text.revealForDisplay().contains(name)
        case .invited(let room):
            if case .known(.invited) = try facts.ownMembership(of: room, in: snapshot) { return true }
            return false
        case .left(let room):
            if case .known(.left) = try facts.ownMembership(of: room, in: snapshot) { return true }
            return false
        case .banned(let room):
            if case .known(.banned) = try facts.ownMembership(of: room, in: snapshot) { return true }
            return false
        case .knocked(let room):
            if case .known(.knocked) = try facts.ownMembership(of: room, in: snapshot) { return true }
            return false
        case .space(let room):
            guard case .summarised(let summary) = try RoomSummaryRead.summary(of: room, in: snapshot) else {
                return false
            }
            return summary.kind == .space
        case .state(let room, let type, let stateKey):
            if case .content = try facts.state(type, stateKey: stateKey, of: room, in: snapshot) { return true }
            return false
        case .failedSend(let room):
            guard case .summarised(let summary) = try RoomSummaryRead.summary(of: room, in: snapshot) else {
                return false
            }
            return summary.sendQueue == .failed
        case .listedInDirectory:
            return false
        case .reactions(let event, let count):
            return try RelationsRead.reactions(on: event, in: snapshot).map(\.count).reduce(0, +) == Int64(count)
        case .thread(let root, let replies):
            guard case .summary(let summary) = try RelationsRead.threadSummary(of: root, in: snapshot) else {
                return false
            }
            return summary.knownReplies == Int64(replies)
        case .edited(let event, let times):
            guard case .computed(let content) = try RelationsRead.effectiveContent(of: event, in: snapshot) else {
                return false
            }
            return content.editCount == Int64(times)
        case .successor(let room, let successor):
            guard case .summarised(let summary) = try RoomSummaryRead.summary(of: room, in: snapshot) else {
                return false
            }
            return summary.successor == successor
        case .memberPhoto(let user, let room):
            guard case .content(let member) = try facts.state("m.room.member", stateKey: user.rawValue, of: room, in: snapshot) else {
                return false
            }
            return ((try? member.decodeIfPresent(String.self, at: "avatar_url")) ?? nil)?.hasPrefix("mxc://") == true
        case .roomPhoto(let room):
            guard case .summarised(let summary) = try RoomSummaryRead.summary(of: room, in: snapshot) else {
                return false
            }
            return summary.avatar != nil
        case .recentEmoji(let count):
            return try RecentEmojiOrder.read(in: snapshot).recent.count == count
        case .packEnabled(let room, let stateKey):
            return try ImagePacks.available(in: room, in: snapshot).packs.contains { pack in
                pack.id.room == room && pack.id.stateKey == stateKey && pack.source == .enabledGlobally
            }
        case .alertsHidden(let room):
            return try NotificationRulesReading.room(room, of: account, in: snapshot).alertsHidden
        case .tagged(let room, let tag, let order):
            guard case .summarised(let summary) = try RoomSummaryRead.summary(of: room, in: snapshot) else {
                return false
            }
            return summary.tags.entries.contains { $0.name.wireValue == tag && $0.order == order }
        case .identityChanged(let user):
            return try TrustGraph.userIdentity(of: user, in: snapshot) == .changedUnacknowledged
        case .identityVerified(let user):
            return try TrustGraph.userIdentity(of: user, in: snapshot) == .verified
        case .verifiedIdentityChanged(let user):
            return try TrustGraph.userIdentity(of: user, in: snapshot) == .verifiedThenChanged
        case .summarised(let rooms, let spaces):
            for room in rooms {
                guard case .summarised = try RoomSummaryRead.summary(of: room, in: snapshot) else {
                    return false
                }
            }
            for space in spaces {
                guard case .summarised(let summary) = try RoomSummaryRead.summary(of: space, in: snapshot), summary.kind == .space else {
                    return false
                }
            }
            return true
        case .draft, .account, .blockedSend, .ownDeviceUnverified, .typing, .redacted:
            return false
        }
    }

    /// Whether an event's stored JSON is its redacted form: a `content` with no member, as the redaction algorithm leaves
    /// a message or an encrypted event.
    nonisolated static func isRedacted(_ source: String) -> Bool {
        guard case .object(let object) = (try? JSONDocument.parse(Array(source.utf8)).root.value()) ?? .null,
            case .object(let content) = object[JSONKey("content")] ?? .null
        else {
            return false
        }
        return content.members.isEmpty
    }

    /// Whether Fabric's store holds `event` and has not decrypted it: an encrypted event whose session's key no device
    /// of Fabric's received yet (row 15's late key, before it comes).
    static func storedUndecrypted(_ event: EventId, in room: RoomId, readers: ReaderPool) async -> Bool {
        let read = try? await readers.read { snapshot throws(StoreFailure) -> Bool in
            guard case .interned(let reference) = try snapshot.lookup(event) else {
                return false
            }
            if case .decrypted = try DecryptedPayloadReader().read(reference.nid, in: snapshot) {
                return false
            }
            return true
        }.value
        return read ?? false
    }

    /// Whether the newest rows of `room`'s timeline hold a gap before `event` and no row of `missing`.
    static func gap(before event: EventId, missing: EventId, in room: RoomId, readers: ReaderPool) async throws -> Bool {
        let windows = TimelineWindows(reader: RepositoryReader(readers: readers, area: .timeline, migrations: .empty))
        guard case .window(let window) = try await windows.window(room: room, .latest(try WindowRows(TimelineWindow.maximumRows))).value else {
            return false
        }
        let events = window.items.map { row -> EventId? in if case .event(let stored) = row.content { stored.id } else { nil } }
        guard let index = events.firstIndex(of: event) else {
            return false
        }
        let gapBefore = window.items[..<index].contains { if case .gap = $0.content { true } else { false } }
        return gapBefore && !events.contains(missing)
    }

    /// The expectations of `manifest` Fabric's store does not meet once the scene settled until it meets them all or
    /// came to rest: a clone reads them while its app is still taking up the cloned store (the runtime owning its
    /// accounts, its readers open).
    static func settledUnmet(_ manifest: CorpusManifest, in session: AccountSession, scene: DesignScene) async throws -> [CorpusRow: [CorpusExpectation]] {
        do {
            try await scene.settle("every expectation in the clone's store") { (try? await unmet(manifest, in: session, scene: scene).isEmpty) ?? false }
        } catch DesignSceneFailure.rested {
        }
        return try await unmet(manifest, in: session, scene: scene)
    }

    /// The first event of `room`'s latest window that follows a gap, read as `gap(before:missing:in:readers:)` reads the
    /// window; nil when the window holds no gap followed by an event.
    static func firstEventAfterGap(in room: RoomId, readers: ReaderPool) async throws -> EventId? {
        let windows = TimelineWindows(reader: RepositoryReader(readers: readers, area: .timeline, migrations: .empty))
        guard case .window(let window) = try await windows.window(room: room, .latest(try WindowRows(TimelineWindow.maximumRows))).value else {
            return nil
        }
        guard let gap = window.items.firstIndex(where: { if case .gap = $0.content { true } else { false } }) else {
            return nil
        }
        return window.items[gap...].lazy.compactMap { row -> EventId? in if case .event(let stored) = row.content { stored.id } else { nil } }.first
    }

    /// A room display name as the list shows its text.
    nonisolated static func text(of name: RoomDisplayName) -> String {
        switch name {
        case .named(let text), .invitedBy(let text): text.revealForDisplay()
        case .alias(let alias): alias.rawValue
        case .heroes(let heroes, _): heroes.map { $0.revealForDisplay() }.joined(separator: ", ")
        case .empty(let former): former.map { $0.revealForDisplay() }.joined(separator: ", ")
        case .roomId(let room): room.rawValue
        }
    }
}
