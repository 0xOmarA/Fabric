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
        /// How a recorded report ends, once followed.
        var report: @Sendable (ReportTarget, String) async -> ReportOutcome = { _, _ in .sent }
        /// Taking a report back.
        var withdrawReport: @Sendable () async -> ReportWithdrawal = { .withdrawn }
        /// Withdrawing a request to join a directory room.
        var cancel: @Sendable (RoomId) async -> DirectoryJoinAnswer = { _ in .queued }
        /// The account's standing in listed rooms.
        var standing: @Sendable ([RoomId]) async -> [RoomId: DirectoryStanding] = { _ in [:] }

        /// A script answering every call by its default.
        init() {}
    }

    /// The answers.
    private let script: Script
    /// What was asked, as text, in order.
    private let log = Mutex<[String]>([])
    /// The reports recorded, by ticket.
    private let reports = Mutex<[ReportTicket: ScriptedReport]>([:])
    /// The answers given so far, counted as each scripted answer returns to the form: the form handles an answer in the
    /// same main-actor job, so when a wait for the n-th answer returns the form shows it.
    let answers = Arrivals()

    /// The source used by the room photo editor's shared avatar in a gallery.
    @MainActor var avatarSource: (any RoomAvatarImages)?

    /// Offers the gallery's scripted portrait source.
    @MainActor func roomPhotoSource() -> (any RoomAvatarImages)? { avatarSource }

    /// Gateways answering by `script`.
    init(_ script: Script = Script()) {
        self.script = script
    }

    /// What was asked so far.
    var asked: [String] {
        log.withLock { $0 }
    }

    /// Records the call.
    private func record(_ text: String) {
        log.withLock { $0.append(text) }
    }

    /// Creates a room.
    func create(_ spec: CreateRoomSpec) async -> RoomCreationOutcome {
        record("create \(spec.name)")
        let answer = await script.create(spec)
        answers.record()
        return answer
    }

    /// Invites a person.
    func invite(_ user: UserId, to room: RoomId) async -> InviteOutcome {
        record("invite \(user.rawValue)")
        let answer = await script.invite(user)
        answers.record()
        return answer
    }

    /// Searches for people.
    func people(matching text: UserText) async throws(StoreFailure) -> PeopleSearchResult {
        let typed = text.revealForDisplay()
        record("people \(typed)")
        let result = await script.people(typed)
        answers.record()
        guard let result else {
            throw .corruptProjection(.searchIndex)
        }
        return result
    }

    /// Applies a setting.
    func apply(_ change: RoomSettingChange, in room: RoomId) async -> RoomSettingOutcome {
        record("apply \(change)")
        let answer = await script.setting(change)
        answers.record()
        return answer
    }

    /// Searches the directory.
    func search(_ query: DirectoryQuery, since: String?) async -> DirectoryAnswer {
        record("search \(query.text) since \(since ?? "-")")
        let answer = await script.search(query, since)
        answers.record()
        return answer
    }

    /// Joins or knocks on a directory room as `action` says.
    func join(_ room: PublicRoomSummary, as action: DirectoryJoinAction, via server: ServerName?, reason: StatedReason) async -> DirectoryJoinAnswer {
        record("\(Self.word(action)) \(room.id.rawValue)\(Self.suffix(reason))")
        let answer = await script.enter(room.id, action)
        answers.record()
        return answer
    }

    /// Withdraws a request to join a directory room.
    func cancelRequest(_ room: PublicRoomSummary) async -> DirectoryJoinAnswer {
        record("cancel \(room.id.rawValue)")
        let answer = await script.cancel(room.id)
        answers.record()
        return answer
    }

    /// The account's standing in `rooms`, as the script says.
    func standing(in rooms: [RoomId]) async -> [RoomId: DirectoryStanding] {
        await script.standing(rooms)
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
        let answer = await script.children(after)
        answers.record()
        return answer
    }

    /// Joins a space child.
    func join(_ child: SpaceChild) async -> JoinAnswer {
        record("join \(child.id.rawValue)")
        let answer = await script.join(child.id)
        answers.record()
        return answer
    }

    /// Asks to join a space child.
    func knock(_ child: SpaceChild, reason: StatedReason) async -> JoinAnswer {
        record("knock \(child.id.rawValue)\(Self.suffix(reason))")
        let answer = await script.join(child.id)
        answers.record()
        return answer
    }

    /// Records a report, numbered from 1.
    func submit(_ target: ReportTarget, reason: String) async -> ReportSubmission {
        record("report \(reason)")
        let ticket = reports.withLock { reports in
            let ticket = ReportTicket(bytes: [UInt8(reports.count + 1)])
            reports[ticket] = ScriptedReport(target: target, reason: reason)
            return ticket
        }
        return .recorded(ticket)
    }

    /// Follows a recorded report: the script's answer.
    func end(of ticket: ReportTicket) async -> ReportOutcome {
        guard let report = reports.withLock({ $0[ticket] }) else {
            return .failed(.connection(.internalFault))
        }
        let answer = await script.report(report.target, report.reason)
        answers.record()
        return answer
    }

    /// Takes a recorded report back: the script's answer.
    func withdraw(_ ticket: ReportTicket) async -> ReportWithdrawal {
        record("withdraw report \(ticket.bytes.first ?? 0)")
        return await script.withdrawReport()
    }
}

/// A report the scripted gateways recorded.
struct ScriptedReport: Sendable {
    /// What is reported.
    let target: ReportTarget
    /// The reason.
    let reason: String
}
