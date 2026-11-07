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
    /// render and how to leave the state again.
    func enter(_ state: CorpusState) async throws -> CorpusStateEntry {
        switch state {
        case .heldSend: try await enterHeldSend()
        case .pacedUpload: try await enterPacedUpload()
        case .transportFailure: try await enterTransportFailure()
        case .remoteAliasJoin: try await enterRemoteAliasJoin()
        case .aclJoin: try await enterACLJoin()
        case .remoteDirectory: try await enterRemoteDirectory()
        case .serverNotice: try await enterServerNotice()
        case .storageFull: try await enterStorageFull()
        case .softLogout: try await enterSoftLogout()
        }
    }

    /// Enters and leaves each of `row`'s states, recording each one the window selected.
    func checkStates(of row: CorpusRow) async throws {
        for state in CorpusState.allCases where state.row == row {
            let entry = try await enter(state)
            manifest.select(state.selection, for: row)
            try await entry.withdraw()
            manifest.made(state.part)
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
        return CorpusStateEntry(window: window, selection: .aliasNotFound, words: [AppCopy.aliasUnknown], shown: { prompts.informations }) {
            for match in patterns.flatMap(\.0) {
                world.server.stopAnswering(match)
            }
        }
    }

    /// Row 18's join refused by a server ACL: "Ridge Team", listed in `example.org`'s directory and hosted on
    /// `example.net`, whose ACL denies `example.org`; the join from the window's directory form is refused with 403
    /// `M_FORBIDDEN` (`DesignRoutes.aclRefusal`) and the form says so.
    private func enterACLJoin() async throws -> CorpusStateEntry {
        let world = scene.worlds.org
        let room = try RoomId(Self.aclRoom)
        if !world.routes.isListed(room) {
            world.routes.publish(
                DirectoryEntry(room: room, name: "Ridge Team", topic: "Hosted on example.net", alias: nil, joinedMembers: 4, joinRule: "public", worldReadable: false, guestCanJoin: false))
        }
        let matches = Self.clientPaths("join/", room.rawValue).map { RequestPattern(.post, $0) }
            + Self.clientPaths("rooms/", room.rawValue).map { RequestPattern(.post, $0 + "/join") }
        for match in matches {
            world.server.answerAlways(match, with: .response(DesignRoutes.aclRefusal))
        }
        let directory = try await scene.presentDirectory(searching: "Ridge", until: room)
        guard let listed = directory.model.state.rooms.first(where: { $0.id == room }) else {
            throw CorpusFailure.fabric("the directory does not list Ridge Team")
        }
        directory.model.join(listed)
        let model = directory.model
        /* Refused as the ACL refuses it, M_FORBIDDEN: a join refused for any other reason is not this state. */
        try await scene.settle("the directory form saying the join was refused") {
            if case .joinRefused(let refusal) = model.state.notice, case .rejected(let code) = refusal.reason { code.rawValue == "M_FORBIDDEN" } else { false }
        }
        return CorpusStateEntry(
            window: directory.window, selection: .joinRefused, words: model.state.notice.map { [RoomCopy.notice($0)] } ?? [],
            shown: { model.state.notice.map { [RoomCopy.notice($0)] } ?? [] }
        ) {
            for match in matches {
                world.server.stopAnswering(match)
            }
        }
    }

    /// Row 18's directory of `example.net`, which fails to connect (`DesignRoutes.unreachableDirectory`): the window's
    /// directory form, asked for that server's rooms, says it could not list them.
    private func enterRemoteDirectory() async throws -> CorpusStateEntry {
        let world = scene.worlds.org
        /* An empty search lists the directory with GET, a search with terms with POST: both name the server. */
        let matches = [RequestPattern(.get, "/_matrix/client/v3/publicRooms"), RequestPattern(.post, "/_matrix/client/v3/publicRooms")]
        for match in matches {
            world.server.answerAlways(match, with: .response(DesignRoutes.unreachableDirectory))
        }
        let directory = try await scene.presentDirectory()
        let model = directory.model
        model.search(text: "", server: try ServerName(DesignWorlds.other))
        try await scene.settleOnClock("the directory form saying example.net's directory failed", within: DirectoryModel.limit) {
            model.state.activity == .idle && model.state.notice != nil
        }
        return CorpusStateEntry(
            window: directory.window, selection: .directoryFailed, words: model.state.notice.map { [RoomCopy.notice($0)] } ?? [],
            shown: { model.state.notice.map { [RoomCopy.notice($0)] } ?? [] }
        ) {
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
    /// The words the window shows only in the state, in Fabric's own copy (a form's notice, a banner's line): what a
    /// render of the state must draw.
    let words: [String]
    /// The words the window's models give it to show now: a SwiftUI form leaves no text runs in a sidecar and builds no
    /// accessibility elements offscreen, so its notice is read from the model the form draws (as the directory's
    /// listing is), at the moment of each render.
    let shown: @MainActor () -> [String]
    /// Withdraws the state's answers and faults.
    let withdraw: @MainActor () async throws -> Void
}
