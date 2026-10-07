import FabricCore
import Synchronization

@testable import FabricUI

/// One scripted fake of every room administration gateway: each answers by a closure the test sets and records what it
/// was asked, so the room forms are tested against every answer the real gateways can give.
final class ScriptedRoomGateways: RoomCreating, RoomInviting, RoomSettingsEditing, RoomDirectorySearching, SpaceBrowsing, Reporting, Sendable {
    /// What the gateways answer.
    struct Script: Sendable {
        /// Creating a room.
        var create: @Sendable (CreateRoomSpec) async -> RoomCreationOutcome = { _ in .failed(.storage) }
        /// Inviting a person.
        var invite: @Sendable (UserId) async -> InviteOutcome = { _ in .invited }
        /// Changing a setting.
        var setting: @Sendable (RoomSettingChange) async -> RoomSettingOutcome = { _ in .applied }
        /// Searching the directory.
        var search: @Sendable (DirectoryQuery, String?) async -> DirectoryAnswer = { _, _ in .page(DirectoryPage(rooms: [], nextBatch: nil)) }
        /// Joining a directory room or a space child.
        var join: @Sendable (RoomId) async -> JoinAnswer = { _ in .joined }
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
        while asked.count < count {
            await Task.yield()
        }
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

    /// Joins a directory room.
    func join(_ room: PublicRoomSummary, via server: ServerName?) async -> JoinAnswer {
        record("join \(room.id.rawValue)")
        return await script.join(room.id)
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
