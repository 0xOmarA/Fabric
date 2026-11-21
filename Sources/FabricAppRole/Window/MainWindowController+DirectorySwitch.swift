internal import AppKit
internal import FabricAPI
internal import FabricAccount
internal import FabricComponents
internal import FabricCore
internal import FabricPresentation
internal import FabricStrings
internal import FabricSync
internal import FabricUI
internal import Foundation
internal import os

/// The Room Directory card (DESIGN 3.18.4, 3.18.11, 3.18.12). Its switch presents a confirmed answer; an unreadable
/// answer presents an in-card Retry. Guests have no directory route, and members without canonical-alias power
/// see a confirmed answer read-only. While one edit is in flight the switch holds its last confirmed value and
/// the progress line names the requested change. The switch and write Retry decline a click that only brings
/// Fabric forward. The read Retry asks only for the current value and redraws only this card.
extension MainWindowController {
    /// Reads the directory listing when Settings first needs it or when that card's Retry is pressed.
    func readDirectoryListing(of room: RoomId, into tab: RoomSettingsTabController, session: AccountSession, retry: Bool = false) {
        guard tab.isShown, !Self.isGuest(session), details.room == room else { return }
        if details.directory.room != room {
            details.directory = DirectorySwitchState(room: room)
        }
        guard details.directory.reading == nil, details.directory.confirmed == nil, retry || details.directory.readProblem == nil else { return }
        if let request = session.surface.admin.directoryChanges.current(in: room) {
            details.directory.room = room
            details.directory.confirmed = request.confirmed
            details.directory.pending = request.requested
            return
        }
        let readID = UUID()
        details.directory.reading = readID
        let admin = session.surface.admin.roomSettings
        session.ui.spawn { [weak self, weak tab, weak session] _ in
            let read = await admin.directoryVisibility(of: room)
            guard let self, let session, self.session === session, self.details.room == room, self.details.directory.reading == readID else {
                return
            }
            self.details.directory.reading = nil
            switch read {
            case .success(let visibility):
                self.details.directory.confirmed = visibility
                self.details.directory.readProblem = nil
            case .failure(let failure):
                self.details.directory.readProblem = FormsCopy.listingReadFailed
                Log.ui.notice("the room's directory listing could not be read: \(cases: failure)")
            }
            if let currentTab = self.details.sheet?.settings as? RoomSettingsTabController ?? tab {
                self.refreshDirectoryCard(in: currentTab, room: room, session: session)
            }
        }
    }

    /// The Room Directory card shows the confirmed switch or the first read's failure and local Retry.
    func directoryCard(actions: RoomAdminActions, tab: RoomSettingsTabController, room: RoomId, session: AccountSession) -> NSView? {
        guard !Self.isGuest(session) else {
            return nil
        }
        guard details.directory.room == room else { return nil }
        guard let server = details.directory.confirmed else {
            return directoryReadCard(actions: actions, tab: tab, room: room, session: session)
        }
        let pending = session.surface.admin.directoryChanges.current(in: room)
        let editable = mayEditDirectory && pending == nil
        let wanted: DirectoryVisibility = server == .listed ? .unlisted : .listed
        let row = SettingsRow.toggle(
            title: L10n.roomAdminDirectorySwitch(), line: L10n.roomAdminDirectoryLine(server: session.surface.account.userId.server.rawValue),
            isOn: server == .listed, action: editable ? #selector(RoomAdminActions.fire(_:)) : nil)
        let handlers: [@MainActor () -> Void] =
            editable
            ? [{ [weak self, weak tab] in
                if let tab {
                    self?.setDirectoryListing(wanted, tab: tab, room: room)
                }
            }] : []
        var footer: NSView?
        if let pending {
            let sentence = FormKit.label(FormsCopy.changingDirectoryVisibility(pending.requested == .listed), font: FormKit.metaFont, ink: .metaText)
            footer = AppKitFormLayout.submissionProgress(indicator: SlackSpinnerView(), sentence: sentence)
        } else if let problem = details.directory.problem, let retry = details.directory.retry, editable {
            let line = FormWeatherLine(
                problem, buttonTitle: L10n.roomAdminTryAgain(), target: actions, action: #selector(RoomAdminActions.fire(_:)), reach: .others)
            line.button?.tag = actions.add { [weak self, weak tab] in
                if let tab {
                    self?.setDirectoryListing(retry, tab: tab, room: room)
                }
            }
            footer = line
        } else if let problem = details.directory.problem {
            footer = FormWeatherLine(problem)
        }
        return adminCard(L10n.roomAdminDirectoryTitle(), rows: [row], handlers: handlers, actions: actions, readOnly: !mayEditDirectory, footer: footer)
    }

    /// An unreadable listing stays visible and retries only its own read.
    private func directoryReadCard(actions: RoomAdminActions, tab: RoomSettingsTabController, room: RoomId, session: AccountSession) -> NSView? {
        guard let problem = details.directory.readProblem else { return nil }
        let row: SettingsRow
        if details.directory.reading != nil {
            let sentence = FormKit.label(FormsCopy.listingReading, font: FormKit.metaFont, ink: .metaText)
            row = .status(AppKitFormLayout.submissionProgress(indicator: SlackSpinnerView(), sentence: sentence))
        } else {
            let line = FormWeatherLine(
                problem, buttonTitle: L10n.roomAdminTryAgain(), target: actions, action: #selector(RoomAdminActions.fire(_:)))
            line.button?.tag = actions.add { [weak self, weak tab, weak session] in
                guard let self, let tab, let session, self.session === session else { return }
                self.readDirectoryListing(of: room, into: tab, session: session, retry: true)
                self.refreshDirectoryCard(in: tab, room: room, session: session)
            }
            row = .status(line)
        }
        return adminCard(L10n.roomAdminDirectoryTitle(), rows: [row], handlers: [], actions: actions)
    }

    /// Records one change and keeps it pending until the server confirms the outcome.
    func setDirectoryListing(_ wanted: DirectoryVisibility, tab: RoomSettingsTabController, room: RoomId) {
        guard let session, session.ui.isLive, !Self.isGuest(session), details.room == room, mayEditDirectory,
            let confirmed = details.directory.confirmed, wanted != confirmed
        else {
            return
        }
        let changes = session.surface.admin.directoryChanges
        guard let request = changes.begin(wanted, after: confirmed, in: room) else {
            return
        }
        details.directory.pending = wanted
        details.directory.problem = nil
        details.directory.retry = nil
        refreshDirectoryCard(in: tab, room: room, session: session)
        let admin = session.surface.admin.roomSettings
        // The confirmed action is recorded before Quit can stop the account. The follow reads its result separately.
        session.ui.record({ await admin.setDirectoryVisibility(wanted, of: room) }) { [weak self, weak tab, weak session] _, outcome in
            let end: CommandEnd
            switch outcome {
            case .queued(let change): end = await admin.follow(change)
            case .refused: end = .failed(.storage)
            case .failed(let failure): end = .failed(failure)
            }
            let answer = await admin.directoryVisibility(of: room)
            guard changes.finish(request, in: room), !Task.isCancelled else { return }
            guard let self, let session, self.session === session, self.details.room == room else {
                return
            }
            self.details.directory.pending = nil
            self.details.directory.reading = nil
            self.details.directory.room = room
            if case .success(let visibility) = answer {
                self.details.directory.confirmed = visibility
            } else {
                self.details.directory.confirmed = request.confirmed
            }
            switch end {
            case .failed(let failure):
                Log.ui.notice("a directory listing change failed: \(cases: failure)")
                self.details.directory.problem = RoomAdminCopy.failure(failure)
                self.details.directory.retry = wanted
            case .accepted:
                if case .failure = answer {
                    self.details.directory.problem = FormsCopy.listingReadBackFailed
                }
            case .withdrawn, .stoppedWaiting:
                break
            }
            if let currentTab = self.details.sheet?.settings as? RoomSettingsTabController ?? tab {
                self.refreshDirectoryCard(in: currentTab, room: room, session: session)
            }
        }
    }

    /// Whether the selected account can publish or remove the room's directory listing.
    private var mayEditDirectory: Bool {
        (try? EventType("m.room.canonical_alias")).map { details.facts?.capabilities.sendState($0, stateKey: "") == .allowed } ?? false
    }

    /// Whether `session`'s account is a guest.
    private static func isGuest(_ session: AccountSession) -> Bool {
        if case .guest = session.capabilities.current.tokenAccess {
            return true
        }
        return false
    }
}

/// What Room Settings' directory switch shows for the open details' room.
struct DirectorySwitchState {
    /// The room the answer is for.
    var room: RoomId?
    /// The server's last confirmed answer.
    var confirmed: DirectoryVisibility?
    /// The requested value while the switch's caption says the write is pending.
    var pending: DirectoryVisibility?
    /// Why the last change failed, said under the card.
    var problem: String?
    /// The change Try Again sends.
    var retry: DirectoryVisibility?
    /// Why the initial read remains unavailable, scoped to the shown room.
    var readProblem: String?
    /// Which listing read is still allowed to update this card.
    var reading: UUID?
}

/// One reserved directory edit, retained beyond the life of a single Settings card.
struct DirectoryListingEdit: Equatable {
    /// Distinguishes the pending operation from a later edit with the same requested value.
    let id = UUID()
    /// The server's answer before the edit.
    let confirmed: DirectoryVisibility
    /// The visibility being requested.
    let requested: DirectoryVisibility
}

/// Serialises the directory edits of an account by room without blocking other rooms.
@MainActor
final class DirectoryListingChanges {
    /// The writes waiting for the server's result.
    private var requests: [RoomId: DirectoryListingEdit] = [:]

    /// Starts empty even when the account backends are constructed off the main actor.
    nonisolated init() {}

    /// The latest request while it is in flight.
    func current(in room: RoomId) -> DirectoryListingEdit? { requests[room] }

    /// Reserves this room's edit slot until its write and result read are done.
    func begin(_ requested: DirectoryVisibility, after confirmed: DirectoryVisibility, in room: RoomId) -> DirectoryListingEdit? {
        guard requests[room] == nil else { return nil }
        let request = DirectoryListingEdit(confirmed: confirmed, requested: requested)
        requests[room] = request
        return request
    }

    /// Releases the edit slot when its own result is ready.
    func finish(_ request: DirectoryListingEdit, in room: RoomId) -> Bool {
        guard requests[room] == request else { return false }
        requests[room] = nil
        return true
    }
}
