import AppKit
import FabricAPI
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricTestHarness
import FabricTestServer
import FabricUI
import FabricWork
import Foundation

/// The render-time states of DESIGN.md 5.2 (rows 17 to 19, 21 and 23): states a render makes rather than data the store
/// holds. For each, the corpus installs its answer or fault on a world, makes the window act, settles until the window
/// selects the state, and later withdraws the answer (`CorpusStateEntry.withdraw`), so `designCorpusSeedsEveryListedState`
/// sees each state selected and the render suites draw each while it holds.
extension DesignCorpus {
    /// Enters `state`: its answers installed, the window acting, settled until the window selects it; the window to
    /// render and how to leave the state again. A state drawn as a banner or a form's notice calls `before` with the
    /// window that will draw it just before the action that brings it, so a render can be taken of the window without it
    /// (a form's, the same form without the notice).
    func enter(_ state: CorpusState, before: StateBaseline = { _ in }) async throws -> CorpusStateEntry {
        switch state {
        case .heldSend: try await enterHeldSend()
        case .pacedUpload: try await enterPacedUpload()
        case .transportFailure: try await enterTransportFailure()
        case .remoteAliasJoin: try await enterRemoteAliasJoin()
        case .aclJoin: try await enterACLJoin(before: before)
        case .remoteDirectory: try await enterRemoteDirectory(before: before)
        case .serverNotice: try await enterServerNotice()
        case .storageFull: try await enterStorageFull(before: before)
        case .softLogout: try await enterSoftLogout(before: before)
        }
    }

    /// Enters and leaves each of `row`'s states, recording each one the window selected.
    func checkStates(of row: CorpusRow) async throws {
        for state in CorpusState.allCases where state.row == row {
            let entry = try await enter(state)
            manifest.select(state.selection, for: row)
            try await entry.withdraw()
            for part in state.parts {
                manifest.made(part)
            }
        }
    }

    // MARK: Row 18

    /// Row 18's join of `#remote:example.net`: its resolution finds nothing and its join fails on the server, as tuwunel
    /// answers both while `example.net` is unreachable (`DesignRoutes.unreachableAlias`, `.unreachableJoin`); the
    /// window's room link resolves the alias first and tells the user it found no room.
    private func enterRemoteAliasJoin() async throws -> CorpusStateEntry {
        let world = scene.worlds.org
        let alias = try RoomAlias(Self.remoteAlias)
        let patterns = [
            (Self.clientPaths("directory/room/", alias.rawValue).map { RequestPattern(.get, $0) }, DesignRoutes.unreachableAlias),
            (Self.clientPaths("join/", alias.rawValue).map { RequestPattern(.post, $0) }, DesignRoutes.unreachableJoin),
        ]
        for (matches, answer) in patterns {
            for match in matches {
                world.server.answerAlways(match, with: .response(answer))
            }
        }
        guard let controller = scene.composition.window, let window = controller.window else {
            throw CorpusFailure.fabric("no main window")
        }
        let prompts = scene.prompts
        controller.navigate(to: .room(session.surface.key, .alias(alias), via: []))
        try await scene.settle("the window telling that #remote:example.net was not found") { prompts.informations.contains(AppCopy.aliasUnknown) }
        return CorpusStateEntry(window: window, selection: .aliasNotFound, drawn: .prompt([AppCopy.aliasUnknown])) {
            for match in patterns.flatMap(\.0) {
                world.server.stopAnswering(match)
            }
        }
    }

    /// Row 18's join refused by a server ACL: "Ridge Team", listed in `example.org`'s directory and hosted on
    /// `example.net`, whose ACL denies `example.org`; the join from the window's directory form is refused with 403
    /// `M_FORBIDDEN` (`DesignRoutes.aclRefusal`) and the form says so; `before` sees the form listing the room just
    /// before the join, without the notice.
    private func enterACLJoin(before: StateBaseline) async throws -> CorpusStateEntry {
        let world = scene.worlds.org
        let room = try RoomId(Self.aclRoom)
        if !world.routes.isListed(room) {
            world.routes.publish(
                DirectoryEntry(room: room, name: "Ridge Team", topic: "Hosted on example.net", alias: nil, joinedMembers: 4, joinRule: "public", worldReadable: false, guestCanJoin: false))
        }
        let matches = Self.clientPaths("join/", room.rawValue).map { RequestPattern(.post, $0) }
            + Self.clientPaths("rooms/", room.rawValue).map { RequestPattern(.post, $0 + "/join") }
        let directory = try await scene.presentDirectory(searching: "Ridge", until: room)
        let model = directory.model
        guard let listed = model.state.rooms.first(where: { $0.id == room }) else {
            throw CorpusFailure.fabric("the directory does not list Ridge Team")
        }
        let refused: (String) -> Bool = { code in
            if case .joinRefused(let refusal) = model.state.notice, case .rejected(let given) = refusal.reason { given.rawValue == code } else { false }
        }
        try await before(directory.window)
        for match in matches {
            world.server.answerAlways(match, with: .response(DesignRoutes.aclRefusal))
        }
        model.join(listed)
        /* Refused as the ACL refuses it, M_FORBIDDEN: a join refused for any other reason is not this state. The form's
           attempt runs to its own deadline on the clock, which may lie beyond the rest patience. */
        try await scene.settleOnClock("the directory form saying the join was refused", within: DirectoryModel.limit) { refused("M_FORBIDDEN") }
        let notice = model.state.notice.map(RoomCopy.notice) ?? ""
        return CorpusStateEntry(window: directory.window, selection: .joinRefused, drawn: .formNotice(notice)) {
            for match in matches {
                world.server.stopAnswering(match)
            }
        }
    }

    /// Row 18's directory of `example.net`, which fails to connect (`DesignRoutes.unreachableDirectory`): the window's
    /// directory form, asked for that server's rooms, says it could not list them; `before` sees the form as it opened,
    /// which draws the same fields and the same empty results without the notice (the search fields keep their own text).
    private func enterRemoteDirectory(before: StateBaseline) async throws -> CorpusStateEntry {
        let world = scene.worlds.org
        /* An empty search lists the directory with GET, a search with terms with POST: both name the server. */
        let matches = [RequestPattern(.get, "/_matrix/client/v3/publicRooms"), RequestPattern(.post, "/_matrix/client/v3/publicRooms")]
        let directory = try await scene.presentDirectory()
        let model = directory.model
        try await before(directory.window)
        for match in matches {
            world.server.answerAlways(match, with: .response(DesignRoutes.unreachableDirectory))
        }
        model.search(text: "", server: try ServerName(DesignWorlds.other))
        try await scene.settleOnClock("the directory form saying example.net's directory failed", within: DirectoryModel.limit) {
            model.state.activity == .idle && model.state.notice != nil
        }
        let notice = model.state.notice.map(RoomCopy.notice) ?? ""
        return CorpusStateEntry(window: directory.window, selection: .directoryFailed, drawn: .formNotice(notice)) {
            for match in matches {
                world.server.stopAnswering(match)
            }
        }
    }

    /// The alias of row 18's remote room.
    static let remoteAlias = "#remote:example.net"
    /// Row 18's room whose server ACL denies `example.org`.
    static let aclRoom = "!ridge-team:example.net"

    /// The client-API paths of `prefix` followed by `identifier`, in each encoding a client may use.
    static func clientPaths(_ prefix: String, _ identifier: String) -> [String] {
        let encodings = [segment(identifier), identifier.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? identifier]
        return Array(Set(encodings)).sorted().map { "/_matrix/client/v3/" + prefix + $0 }
    }
}

/// A state a render makes (DESIGN.md 5.2 rows 17 to 19, 21 and 23), by row.
enum CorpusState: String, CaseIterable, Sendable {
    /// Row 17: Noor's send held on the world.
    case heldSend
    /// Row 17: Noor's file upload reported at 40 percent and held on the world.
    case pacedUpload
    /// Row 17: Fabric's transport failing.
    case transportFailure
    /// Row 18: a join of `#remote:example.net` while `example.net` is unreachable.
    case remoteAliasJoin
    /// Row 18: a join a server ACL refuses.
    case aclJoin
    /// Row 18: `example.net`'s directory while it is unreachable.
    case remoteDirectory
    /// Row 19: the pinned server notice.
    case serverNotice
    /// Row 19: the account store's disk full.
    case storageFull
    /// Row 19: a soft logout; entered last, since the account stays signed out softly.
    case softLogout

    /// The row the state belongs to.
    var row: CorpusRow {
        switch self {
        case .heldSend, .pacedUpload, .transportFailure: .delays
        case .remoteAliasJoin, .aclJoin, .remoteDirectory: .federation
        case .serverNotice, .storageFull, .softLogout: .health
        }
    }

    /// The row's parts the state makes: its own, and for the transport failure the list's offline line, which the
    /// freshness board gives it once Fabric counts the server unreachable.
    var parts: [RowPart] {
        switch self {
        case .transportFailure: [.transportFailure, .offlineLine]
        default: [part]
        }
    }

    /// The row's part the state makes.
    var part: RowPart {
        switch self {
        case .heldSend: .heldSend
        case .pacedUpload: .pacedUpload
        case .transportFailure: .transportFailure
        case .remoteAliasJoin: .remoteAliasJoin
        case .aclJoin: .aclJoin
        case .remoteDirectory: .remoteDirectory
        case .serverNotice: .serverNotice
        case .storageFull: .storageFull
        case .softLogout: .softLogout
        }
    }

    /// What the window selects in the state.
    var selection: CorpusWindowState {
        switch self {
        case .heldSend: .pendingSend
        case .pacedUpload: .uploadHeld
        case .transportFailure: .transportFailed
        case .remoteAliasJoin: .aliasNotFound
        case .aclJoin: .joinRefused
        case .remoteDirectory: .directoryFailed
        case .serverNotice: .serverNoticeShown
        case .storageFull: .storageBanner
        case .softLogout: .reauthentication
        }
    }
}

/// A state the corpus entered: the window that shows it and how to leave it.
struct CorpusStateEntry {
    /// The window to render: the main window or the form that shows the state.
    let window: NSWindow
    /// What the window selected.
    let selection: CorpusWindowState
    /// How the window draws the state, which a render of it checks.
    let drawn: StateDrawing
    /// Withdraws the state's answers and faults.
    let withdraw: @MainActor () async throws -> Void
}

/// How a window draws a render-time state, so a render is checked against the picture: words among its text runs, a
/// health banner, or a form's notice, drawn as a text run or other drawn text of the sidecar with ink in its frame
/// (`RenderedText`).
enum StateDrawing {
    /// These words in Fabric's own copy are among the window's text runs and labels.
    case text([String])
    /// The health banner's host view is shown with a frame, and its region changed against the render before.
    case banner
    /// The form's notice, these words: drawn in the render and not in the one `before` took of the same form.
    case formNotice(String)
    /// The window told the user in a prompt (an alert, which offscreen renders do not draw), with these words.
    case prompt([String])
}

/// What a state calls with its window just before the action that brings it.
typealias StateBaseline = @MainActor (NSWindow) async throws -> Void
