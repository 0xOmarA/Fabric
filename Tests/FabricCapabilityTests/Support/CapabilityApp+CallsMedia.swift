import AppKit
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestHarness
import FabricUI
import FabricVoIP
import Foundation

/// Driving the composed app's calls, media and conversation details as a user would (PLAN W15.2): the menu bar's
/// commands, the call window's and the ring mirror's buttons, the composer's Add menu, a media row's double click and a
/// details row's press. Each press runs as an AppKit event does (`act(_:)`), and every wait settles the app with the
/// server's listener (`settle(_:until:)`).
extension CapabilityApp {
    // MARK: Commands

    /// Chooses `command` from the menu bar once the window's validation enables it, as the user would.
    func choose(_ command: MenuCommand) async throws {
        let window = try window
        try await settle("\(command) enabled in the menu bar") { window.canPerform(command) }
        await act { window.perform(command) }
    }

    // MARK: Calls

    /// The shown account's calls.
    var calls: AccountCalls {
        get throws {
            try session.calls
        }
    }

    /// The call of `room` that has not ended, as the account's calls last reported it.
    func call(in room: RoomId) throws -> CallSessionSnapshot? {
        try calls.live[room]
    }

    /// Settles until the call of `room` is in a phase `matches` accepts, and returns it.
    func settleCall(in room: RoomId, _ what: String, where matches: @escaping (CallSessionPhase) -> Bool) async throws -> CallSessionSnapshot {
        let calls = try calls
        try await settle(what) { calls.live[room].map { matches($0.phase) } == true }
        guard let call = calls.live[room] else {
            throw CapabilityFailure.rested(what, report: "the call ended")
        }
        return call
    }

    /// Presses `control` in the call window of `room` once the window draws it enabled.
    func pressInCallWindow(_ control: CallControl, of room: RoomId) async throws {
        let coordinator = try calls.coordinator
        try await settle("\(control) in the call window") {
            coordinator.window(for: room)?.callViewController.button(for: control).map { !$0.isHidden && $0.isEnabled } == true
        }
        guard let button = coordinator.window(for: room)?.callViewController.button(for: control) else {
            throw CapabilityFailure.rested("\(control) in the call window", report: "the window closed")
        }
        await act { button.performClick(nil) }
    }

    /// Presses `control` (Accept or Decline) in the ring mirror of `room` once it draws it.
    func pressInRing(_ control: CallControl, of room: RoomId) async throws {
        let coordinator = try calls.coordinator
        try await settle("\(control) in the ring mirror") { coordinator.ringPanel(for: room)?.row.button(for: control)?.isEnabled == true }
        guard let button = coordinator.ringPanel(for: room)?.row.button(for: control) else {
            throw CapabilityFailure.rested("\(control) in the ring mirror", report: "the ring ended")
        }
        await act { button.performClick(nil) }
    }

    /// The stage the call window of `room` draws, `nil` without a window: an ended call's window stays open with its
    /// end reason until the user closes it.
    func callWindowStage(of room: RoomId) throws -> CallStage? {
        try calls.coordinator.window(for: room)?.callViewController.content.facts.stage
    }

    /// Settles until tuwunel serves the identity keys of `account`'s signed-in device to `counterpart`, then syncs the
    /// counterpart once, so nio queries them: what nio encrypts in a room with the app's user from then on, it encrypts
    /// for the app's device too.
    func settleKeys(of account: TestAccount, knownTo counterpart: CapabilityCounterpart) async throws {
        let server = server
        try await settle("\(account.userID.rawValue)'s new device's keys at tuwunel", untilAsync: {
            (try? await server.devicesWithKeys(of: account.userID, as: counterpart.account))?.isEmpty == false
        })
        try await counterpart.nio.syncOnce()
    }

    /// The call rows of the shown room's timeline, in order.
    func shownCallEvents() throws -> [ShownCallEvent] {
        try window.timeline.displayed.compactMap { item in
            guard case .call(let call) = item.content else {
                return nil
            }
            return ShownCallEvent(event: call.header.event, sender: call.header.sender, call: call.call.rawValue, kind: call.event)
        }
    }

    // MARK: Media

    /// Chooses `files` from the composer's Add menu (Photos… when `photos`, else Files…), the system's open panel
    /// answering with them, and settles until the composer shows their chips.
    ///
    /// The open panel is asked with the composer's `visual` flag, which decides what it lets the user pick: photos and
    /// videos only for Photos…, any file for Files…. Every flag the chooser was asked with is recorded, and the attach
    /// fails unless the composer asked once with `photos`' own flag, so a Photos… that offers every file type or a
    /// Files… that offers only pictures cannot pass.
    func attach(_ files: [URL], photos: Bool) async throws {
        let window = try window
        guard let composer = window.pane.composer else {
            throw CapabilityFailure.noComposer
        }
        let surface = window.pane.composerSurface
        let asked = ChooserRequests()
        surface.choose = { visual, _, chosen in
            asked.visual.append(visual)
            chosen(files)
        }
        let menu = surface.addMenu()
        let title = photos ? "Photos…" : "Files…"
        guard let item = menu.items.firstIndex(where: { $0.title == title }) else {
            throw CapabilityFailure.noForm("the Add menu's \(title) (\(menu.items.map(\.title)))")
        }
        await act { menu.performActionForItem(at: item) }
        guard asked.visual == [photos] else {
            throw CapabilityFailure.chooser(photos ? "Photos…" : "Files…", asked: asked.visual)
        }
        try await settle("the attachment chips") { composer.attachments.count == files.count }
    }

    /// Presses Return in the shown room's composer through its text view (`pressReturn(in:)`): its chips and text are
    /// sent.
    func pressReturn() async throws {
        guard let composer = try window.pane.composer else {
            throw CapabilityFailure.noComposer
        }
        await pressReturn(in: composer)
    }

    /// The media rows the shown room's timeline draws, in order.
    func shownMedia() throws -> [ShownMedia] {
        try window.timeline.displayed.compactMap { item in
            guard case .media(let media) = item.content else {
                return nil
            }
            return ShownMedia(
                event: media.header.event, sender: media.header.sender, kind: media.kind, name: media.media.filename, url: media.media.url?.rawValue)
        }
    }

    /// Double-clicks the media row of `event` in the shown room's timeline.
    func openMedia(_ event: EventId) async throws {
        let window = try window
        let row = window.timeline.displayed.first { item in
            if case .media(let media) = item.content { media.header.event == event } else { false }
        }
        guard let row, let key = window.timeline.model?.key else {
            throw CapabilityFailure.rested("the media row of \(event.rawValue)", report: "the timeline does not draw it")
        }
        await act { window.pane.openRow(row, in: key) }
    }

    /// The off-screen presentation's recorder: what the app would have ordered on screen.
    var recorder: SurfaceRecorder? {
        guard case .offscreen(let recorder) = parts.presentation else {
            return nil
        }
        return recorder
    }

    /// Every file under the app's caches root whose bytes are `bytes`.
    func cachedFiles(holding bytes: Data) -> [URL] {
        let root = system.paths.cachesRoot
        guard let walk = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey]) else {
            return []
        }
        return walk.compactMap { $0 as? URL }.filter { url in
            (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true && (try? Data(contentsOf: url)) == bytes
        }
    }

    // MARK: Conversations

    /// Opens `room` from the room list as the keyboard does, and settles until the window shows its timeline: also a
    /// conversation the account was removed from, which has no composer.
    func openConversation(_ room: RoomId) async throws {
        let session = try session
        let window = try window
        try await settle("the conversation in the list") { session.listModel.content.items.contains { $0.id == room } }
        await act { session.open(room, origin: .keyboard) }
        try await settle("the conversation shown") { session.shownRoom == room && !window.timeline.displayed.isEmpty }
    }

    /// The list's standing of `room`, `nil` once the list no longer has it.
    func listStanding(of room: RoomId) throws -> RoomListStanding? {
        try session.listModel.content.items.first { $0.id == room }?.standing
    }

    /// Opens the shown conversation's details (its title in the header) and presses the row of the about tab whose
    /// command `matches` accepts, as VoiceOver's press does.
    func pressDetailsRow(_ what: String, where matches: @escaping (DetailsCommand) -> Bool) async throws {
        let window = try window
        await act { window.openConversationDetails() }
        try await settle("the details' \(what)") { Self.detailsRow(in: window, where: matches) != nil }
        guard let row = Self.detailsRow(in: window, where: matches) else {
            throw CapabilityFailure.rested("the details' \(what)", report: "the details closed")
        }
        await act { _ = row.accessibilityPerformPress() }
    }

    /// The row of the open details sheet's about tab whose command `matches` accepts.
    private static func detailsRow(in window: MainWindowController, where matches: (DetailsCommand) -> Bool) -> DetailsRowView? {
        guard let sheet = window.details.sheet else {
            return nil
        }
        sheet.loadViewIfNeeded()
        return sheet.aboutCards.lazy.flatMap(\.rowViews).first { $0.rowCommand.map(matches) == true }
    }

    // MARK: Store

    /// The events of `room` the account's store holds on this Mac, message events (no state key) and state events
    /// apart: what a cleanup leaves of a conversation.
    func storedEvents(of room: RoomId) async throws -> StoredRoomEvents {
        let readers = try session.surface.readers
        return try await readers.read { snapshot throws(StoreFailure) -> StoredRoomEvents in
            StoredRoomEvents(
                messages: try snapshot.query(StoredEventsQuery.messages, room.rawValue).first ?? 0,
                state: try snapshot.query(StoredEventsQuery.state, room.rawValue).first ?? 0)
        }.value
    }
}

/// The `visual` flags the composer asked its file chooser with, in order: true where only photos and videos may be
/// picked (Photos…), false where any file may (Files…).
@MainActor
final class ChooserRequests {
    /// The flags, oldest first.
    var visual: [Bool] = []
}

/// One call row of the shown timeline: the event, its sender, the call it belongs to and what it says.
struct ShownCallEvent: Sendable, Equatable {
    /// The event.
    let event: EventId
    /// Its sender.
    let sender: UserId
    /// Its `call_id`.
    let call: String
    /// What it says.
    let kind: CallEventKind
}

/// One media row of the shown timeline, as a capability test compares it with what the server and nio hold.
struct ShownMedia: Sendable, Equatable {
    /// The placed event.
    let event: EventId
    /// Its sender.
    let sender: UserId
    /// Its kind.
    let kind: MediaKind
    /// Its `filename`.
    let name: String?
    /// Its `url`.
    let url: String?
}

/// How many events of a room the store holds.
struct StoredRoomEvents: Sendable, Equatable {
    /// Events without a state key: messages, reactions, calls and the rest of the timeline.
    let messages: Int64
    /// State events.
    let state: Int64
}

/// The store's count of a room's events by its room ID, message events or state events (DC 3: `event` keyed by
/// `room_ref`'s integer).
nonisolated private enum StoredEventsQuery: StoreQuery {
    /// Events without a state key.
    case messages
    /// State events.
    case state

    /// The room ID.
    typealias Bindings = String
    /// The count.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .messages:
            "SELECT count(*) FROM event AS e JOIN room_ref AS r ON r.room_nid = e.room_nid WHERE r.room_id = ?1 AND e.state_key IS NULL"
        case .state:
            "SELECT count(*) FROM event AS e JOIN room_ref AS r ON r.room_nid = e.room_nid WHERE r.room_id = ?1 AND e.state_key IS NOT NULL"
        }
    }

    /// `sync`.
    var module: SchemaModuleID { .sync }
}
