import AppKit
import FabricAppRole
import FabricCore
import FabricJSON
import FabricPresentation
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// A file refused as too large after its upload started, through the app as it ships: Alice sends a file from the
/// composer's Add › Files… and the app's listener answers its upload `413`, as nginx in front of a homeserver does
/// (`client_max_body_size`, 1 MB by default) with an HTML page and no Matrix error, or as the homeserver itself does
/// with `M_TOO_LARGE`. Either way the message is "Not sent · Too large": its failure line says the file is larger than
/// the server accepts, names no limit (the file is within the server's stated one, so whatever refused it stated none),
/// and its row offers no Try Again, since sending it again cannot help; the upload is not tried again and no message
/// reaches tuwunel.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct UploadTooLargeCapabilityTests {
    /// The upload paths of the content repository.
    static let uploadPath = "^/_matrix/media/v3/upload"

    /// A proxy's bare `413` (an nginx page, no Matrix body) blocks the file as too large, without a limit or Try Again.
    @Test func proxysBare413BlocksTheFileAsTooLargeWithoutTryAgain() async throws {
        // Arrange
        let refusal = ReplacementResponse(
            status: 413, body: .text("<html><head><title>413 Request Entity Too Large</title></head><body>nginx</body></html>"),
            contentType: "text/html")

        // Act
        let seen = try await Self.sendFile(answeredWith: refusal)

        // Assert
        Self.expectBlockedAsTooLarge(seen)
    }

    /// The homeserver's own `413 M_TOO_LARGE` blocks the file the same way.
    @Test func serversTooLargeBlocksTheFileAsTooLargeWithoutTryAgain() async throws {
        // Arrange
        let refusal = ReplacementResponse(status: 413, body: .json(["errcode": "M_TOO_LARGE", "error": "Uploaded file is too large"]))

        // Act
        let seen = try await Self.sendFile(answeredWith: refusal)

        // Assert
        Self.expectBlockedAsTooLarge(seen)
    }

    /// What a file send whose upload was refused left behind.
    struct RefusedSend {
        /// The file's echo.
        let echo: OutgoingEchoItem?
        /// The failure lines the timeline shows.
        let lines: [String]
        /// The names of the actions the file's row offers.
        let offered: [String]
        /// The statuses of the uploads the listener answered.
        let uploads: [Int?]
        /// Alice's messages at tuwunel.
        let messages: Int
    }

    /// Sends a file from Alice's composer while the listener answers its upload with `refusal`, settles until the file
    /// is blocked, and reads what the window, the listener and tuwunel hold.
    private static func sendFile(answeredWith refusal: ReplacementResponse) async throws -> RefusedSend {
        var seen: RefusedSend?
        try await CapabilityScenario.run { scenario in
            let bob = try await scenario.server.registerUser(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await scenario.server.createRoom(as: bob, CapabilityRoomSetup(name: "Files", invite: [alice.userID], members: [alice]))
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.open(room)
            _ = try await app.listener.addRule(ProxyMatch(path: Self.uploadPath), .replace(refusal, forward: .never))
            let file = try MediaCapabilityTests.write(FilesCapabilityTests.notes, named: "notes.txt")
            try await app.attach([file], photos: false)
            try await app.pressReturn()
            try await app.settle("the file blocked") {
                (try? app.fileEcho()).map { if case .blocked = $0.phase { true } else { false } } == true
            }
            try await app.settle("the app at rest after the refusal") { true }
            let uploads = try await app.listener.finishedLog { $0.path.hasPrefix("/_matrix/media/v3/upload") }
            let messages = try await scenario.server.history(of: room, as: bob).filter { $0.type == "m.room.message" && $0.sender == alice.userID }
            seen = RefusedSend(
                echo: try app.fileEcho(), lines: try app.window.timeline.displayed.compactMap(TimelineRowDescription.failureLineLabel(of:)),
                offered: try app.fileRowActions(), uploads: uploads.map(\.status), messages: messages.count)
        }
        return try #require(seen)
    }

    /// The file is blocked as too large, its line names no limit, its row offers Delete and no Try Again, its upload went
    /// once and no message reached tuwunel.
    private static func expectBlockedAsTooLarge(_ seen: RefusedSend) {
        #expect(seen.echo?.phase == .blocked(.fileTooLarge(limit: 0)))
        #expect(seen.lines.count == 1)
        #expect(seen.lines.first?.contains("larger than") == true)
        #expect(seen.lines.first?.contains("(") == false)
        #expect(!seen.offered.contains(TimelineRowAction.tryAgain.title))
        #expect(seen.offered.contains(TimelineRowAction.deleteUnsent.title))
        #expect(seen.uploads == [413])
        #expect(seen.messages == 0)
    }
}

extension CapabilityApp {
    /// The echo of the file the shown room's timeline is sending or holds back; nil when none shows.
    func fileEcho() throws -> OutgoingEchoItem? {
        try window.timeline.displayed.lazy.compactMap { item -> OutgoingEchoItem? in
            if case .outgoing(let echo) = item.content, echo.media != nil { echo } else { nil }
        }.first
    }

    /// The names of the actions the file's row offers (its message menu's and VoiceOver's).
    func fileRowActions() throws -> [String] {
        let timeline = try window.timeline
        guard let row = timeline.displayed.firstIndex(where: { item in
            if case .outgoing(let echo) = item.content { echo.media != nil } else { false }
        }), let view = timeline.table.rowView(atRow: row, makeIfNecessary: true) as? TimelineRowView
        else {
            throw CapabilityFailure.notShown("the file's row")
        }
        return (view.accessibilityCustomActions() ?? []).map(\.name)
    }
}
