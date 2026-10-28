import FabricAPI
import FabricAppRole
import FabricCore
import FabricJSON
import FabricPresentation
import FabricRichText
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// A link to a room the account has not joined, through the app's production composition against tuwunel (ES 1.8.1 and
/// 1.8.2, `room_previews.md`, spec appendices "Routing"): the link Fabric writes is parsed back, `RoomLinks` reads it as
/// not joined with its `via`, and the preview model the account composes (`AccountSurface.makeRoomPreview()`) shows the
/// room from the server's summary, and its events when the room is world-readable.
///
/// Nothing here waits on a clock: each wait follows the preview model's own observation callbacks, and a wait ends on
/// either outcome (a shown preview or a failure), so a regression fails instead of waiting.
@MainActor
@Suite(.serialized, .scratchDirectory, .reservedServerSlots(1))
struct LinkPreviewIntegrationTests {
    /// Alice creates a public room. Bob follows Fabric's own link to it, which names the server in `via`: the link reads
    /// as not joined with that server, the composed preview shows the room's name, member count and a join, and the
    /// summary request carried the link's server.
    @Test func linkToUnjoinedRoomYieldsSummaryPreview() async throws {
        try await AppSurfaceScenario.with(InstanceVariant(suite: "ag-links-link-preview"), user: "bob") { scenario in
            // Arrange
            let alice = try await scenario.instance.registerUser(prefix: "alice")
            let room = try await PublishedRooms.create(["preset": "public_chat", "visibility": "public", "name": "Link Room"], by: alice, in: scenario)
            let server = try ServerName(scenario.instance.serverName)
            let link = try Self.roomLink(Permalink.room(room, canonicalAlias: nil, via: [server]), in: scenario)
            let mark = try await scenario.proxy.logMark()

            // Act
            let state = await scenario.surface.links.state(of: link)
            let shown = try await LinkPreviews.settled(state, in: scenario.surface.makeRoomPreview())
            let summaries = try await scenario.proxy.log(since: mark).filter { $0.path.contains("/room_summary/") || $0.path.contains("/im.nheko.summary/summary/") }

            // Assert
            #expect(state == .notJoined(room, via: [server]))
            #expect(shown?.summary.name == UserText("Link Room"))
            #expect(shown?.summary.joinedMembers == 1)
            #expect(shown?.action == .join)
            #expect(summaries.map { $0.query["via"] } == [server.rawValue])
        }
    }

    /// Alice creates a world-readable room and says something in it. Bob's composed preview of a link to it shows the
    /// summary and then the peeked message, without joining.
    @Test func worldReadableRoomPreviewPeeksEvents() async throws {
        try await AppSurfaceScenario.with(InstanceVariant(suite: "ag-links-link-peek"), user: "bob") { scenario in
            // Arrange
            let alice = try await scenario.instance.registerUser(prefix: "alice")
            let visibility: JSONValue = ["type": "m.room.history_visibility", "state_key": "", "content": ["history_visibility": "world_readable"]]
            let room = try await PublishedRooms.create(
                ["preset": "public_chat", "visibility": "public", "name": "Open Air", "initial_state": [visibility]], by: alice, in: scenario)
            try await LinkPreviews.say("hello from the open air", in: room, as: alice, in: scenario)
            let link = try Self.roomLink(Permalink.room(room, canonicalAlias: nil, via: [try ServerName(scenario.instance.serverName)]), in: scenario)

            // Act
            let state = await scenario.surface.links.state(of: link)
            let shown = try await LinkPreviews.settled(state, in: scenario.surface.makeRoomPreview())
            let membership = try await PublishedRooms.ownMembership(in: room, of: scenario)

            // Assert
            #expect(shown?.summary.worldReadable == true)
            guard case .peeked(let peek)? = shown?.content else {
                Issue.record("the preview of a world-readable room peeked nothing: \(String(describing: shown?.content))")
                return
            }
            #expect(peek.events.compactMap(PreviewIntegrationTests.body).contains("hello from the open air"))
            #expect(membership != .known(.joined))
        }
    }

    /// The room link `text` names, as a click on it resolves for the scenario's account.
    static func roomLink(_ text: String, in scenario: AppSurfaceScenario) throws -> RoomLink {
        guard case .destination(.link(_, let link)) = DestinationParser.resolve(text, in: scenario.surface.key) else {
            throw LinkPreviewsError.notARoomLink(text)
        }
        return link
    }
}

/// The waits and writes of the link preview tests.
@MainActor
enum LinkPreviews {
    /// The preview `model` shows for a link read as `state`, once it settled: opened only for a room the account is not
    /// in, and awaited until it shows the summary with its peek settled (a peek shown or failed) or failed; `nil` for any
    /// other state or a failed preview. The model is closed and its tasks have ended before this returns.
    static func settled(_ state: LinkedRoomState, in model: RoomPreviewModel) async throws -> UnjoinedRoomPreview? {
        guard case .notJoined(let room, let via) = state else {
            return nil
        }
        model.open(.room(room), via: via)
        let settled = try await observedValue { () -> RoomPreviewState? in
            switch model.state {
            case .showing(let preview): isPeeking(preview.content) ? nil : model.state
            case .failed: model.state
            case .idle, .loading: nil
            }
        }
        model.close()
        _ = try await observedValue { model.runningTasks == 0 ? true : nil }
        guard case .showing(let preview) = settled else {
            return nil
        }
        return preview
    }

    /// Whether the peek of a shown preview is still on its way.
    private static func isPeeking(_ content: RoomPreviewContent) -> Bool {
        switch content {
        case .peeking: true
        case .notPeekable, .peeked, .peekFailed: false
        }
    }

    /// Sends a text message `text` into `room` as `account`.
    static func say(_ text: String, in room: RoomId, as account: TestAccount, in scenario: AppSurfaceScenario) async throws {
        let path = "/_matrix/client/v3/rooms/\(PublishedRooms.encoded(room.rawValue))/send/m.room.message/\(UUID().uuidString)"
        _ = try await scenario.instance.request(RawAdminRequest(method: .put, path: path, body: ["msgtype": "m.text", "body": .string(text)]), as: account)
            .requiring(status: 200..<300, path: "send")
    }
}

/// Why a link preview test could not set up.
enum LinkPreviewsError: Error {
    /// The text did not resolve to a room link.
    case notARoomLink(String)
}
