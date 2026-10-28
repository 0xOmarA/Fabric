import FabricCore
import FabricPresentation
import FabricSearch
import FabricStore
import FabricSync
import Synchronization

@testable import FabricUI

/// One scripted fake of every room administration gateway: each answers by a closure the test sets and records what it
/// was asked, so the room forms are tested against every answer the real gateways can give.
final class ScriptedRoomGateways: RoomCreating, RoomInviting, PeopleFinding, RoomSettingsEditing, RoomDirectorySearching, SpaceBrowsing, Reporting, Sendable {
    /// What the gateways answer.
    struct Script: Sendable {
        /// Creating a room.
        var create: @Sendable (CreateRoomSpec) async -> RoomCreationOutcome = { _ in .failed(.storage) }
        /// Inviting a person.
        var invite: @Sendable (UserId) async -> InviteOutcome = { _ in .invited }
        /// Searching for people; `nil` stands for damage of the local people tables.
        var people: @Sendable (String) async -> PeopleSearchResult? = { _ in PeopleSearchResult(people: [], serverFailure: nil) }
        /// Changing a setting.
        var setting: @Sendable (RoomSettingChange) async -> RoomSettingOutcome = { _ in .applied }
        /// Searching the directory.
        var search: @Sendable (DirectoryQuery, String?) async -> DirectoryAnswer = { _, _ in .page(DirectoryPage(rooms: [], nextBatch: nil)) }
        /// Joining a space child.
        var join: @Sendable (RoomId) async -> JoinAnswer = { _ in .joined }
        /// Joining or knocking on a directory room.
        var enter: @Sendable (RoomId, DirectoryJoinAction) async -> DirectoryJoinAnswer = { _, _ in .joined }
        /// Loading children of a space.
        var children: @Sendable (String?) async -> SpaceChildrenAnswer = { _ in .page(SpaceChildrenPage(children: [], nextBatch: nil)) }
        /// Sending a report.
        var report: @Sendable (ReportTarget, String) async -> ReportOutcome = { _, _ in .sent }

        /// A script answering every call by its default.
        init() {}
    }

    /// The answers.
    private let script: Script
    /// What was asked, as text, in order.
    private let log = Mutex<[String]>([])

    /// Gateways answering by `script`.
    init(_ script: Script = Script()) {
        self.script = script
    }

    /// What was asked so far.
    var asked: [String] {
        log.withLock { $0 }
    }

    /// Returns once `count` calls arrived.
    func waitForCalls(_ count: Int) async {
        await yieldUntil { asked.count >= count }
    }

    /// Records the call.
    private func record(_ text: String) {
        log.withLock { $0.append(text) }
    }

    /// Creates a room.
    func create(_ spec: CreateRoomSpec) async -> RoomCreationOutcome {
        record("create \(spec.name)")
        return await script.create(spec)
    }

    /// Invites a person.
    func invite(_ user: UserId, to room: RoomId) async -> InviteOutcome {
        record("invite \(user.rawValue)")
        return await script.invite(user)
    }

    /// Searches for people.
    func people(matching text: UserText) async throws(StoreFailure) -> PeopleSearchResult {
        let typed = text.revealForDisplay()
        record("people \(typed)")
        guard let result = await script.people(typed) else {
            throw .corruptProjection(.searchIndex)
        }
        return result
    }

    /// Applies a setting.
    func apply(_ change: RoomSettingChange, in room: RoomId) async -> RoomSettingOutcome {
        record("apply \(change)")
        return await script.setting(change)
    }

    /// Searches the directory.
    func search(_ query: DirectoryQuery, since: String?) async -> DirectoryAnswer {
        record("search \(query.text) since \(since ?? "-")")
        return await script.search(query, since)
    }

    /// Joins or knocks on a directory room as `action` says.
    func join(_ room: PublicRoomSummary, as action: DirectoryJoinAction, via server: ServerName?, reason: StatedReason) async -> DirectoryJoinAnswer {
        record("\(Self.word(action)) \(room.id.rawValue)\(Self.suffix(reason))")
        return await script.enter(room.id, action)
    }

    /// The word the log uses for a directory action.
    private static func word(_ action: DirectoryJoinAction) -> String {
        switch action {
        case .join, .joinRestricted, .joinRestrictedOrKnock: "join"
        case .knock: "knock"
        case .needsInvitation: "invitation"
        }
    }

    /// The log's text for a stated reason.
    private static func suffix(_ reason: StatedReason) -> String {
        switch reason {
        case .none: ""
        case .stated(let text): " (\(text))"
        }
    }

    /// Loads children.
    func children(of space: RoomId, after: String?) async -> SpaceChildrenAnswer {
        record("children after \(after ?? "-")")
        return await script.children(after)
    }

    /// Joins a space child.
    func join(_ child: SpaceChild) async -> JoinAnswer {
        record("join \(child.id.rawValue)")
        return await script.join(child.id)
    }

    /// Sends a report.
    func report(_ target: ReportTarget, reason: String) async -> ReportOutcome {
        record("report \(reason)")
        return await script.report(target, reason)
    }
}
