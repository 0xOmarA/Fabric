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
        let refusal = ReplacementResponse(
            status: 413, body: .text("<html><head><title>413 Request Entity Too Large</title></head><body>nginx</body></html>"),
            contentType: "text/html")
        try await Self.expectBlockedAsTooLarge(answering: refusal)
    }

    /// The homeserver's own `413 M_TOO_LARGE` blocks the file the same way.
    @Test func serversTooLargeBlocksTheFileAsTooLargeWithoutTryAgain() async throws {
        let refusal = ReplacementResponse(status: 413, body: .json(["errcode": "M_TOO_LARGE", "error": "Uploaded file is too large"]))
        try await Self.expectBlockedAsTooLarge(answering: refusal)
    }

    /// Sends a file whose upload the listener answers with `refusal` and checks the blocked row, the one upload and that
    /// no message reached tuwunel.
    private static func expectBlockedAsTooLarge(answering refusal: ReplacementResponse) async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob", extensions: CapabilityServer.mediaExtensions)
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Files", members: [alice])
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.open(room)
            _ = try await app.listener.addRule(ProxyMatch(path: Self.uploadPath), .replace(refusal, forward: .never))
            let file = try MediaCapabilityTests.write(FilesCapabilityTests.notes, named: "notes.txt")

            // Act
            try await app.attach([file], photos: false)
            try await app.pressReturn()
            try await app.settle("the file blocked") {
                (try? app.fileEcho()).map { if case .blocked = $0.phase { true } else { false } } == true
            }
            try await app.settle("the app at rest after the refusal") { true }

            // Assert
            let echo = try #require(try app.fileEcho())
            let line = try app.window.timeline.displayed.compactMap(TimelineRowDescription.failureLineLabel(of:))
            let offered = try app.fileRowActions()
            let uploads = try await app.listener.finishedLog { $0.path.hasPrefix("/_matrix/media/v3/upload") }
            let messages = try await scenario.server.history(of: room, as: bob.account).filter { $0.type == "m.room.message" && $0.sender == alice.userID }
            #expect(echo.phase == .blocked(.fileTooLarge(limit: 0)))
            #expect(line.count == 1)
            #expect(line.first?.contains("larger than") == true)
            #expect(line.first?.contains("(") == false)
            #expect(!offered.contains(TimelineRowAction.tryAgain.title))
            #expect(offered.contains(TimelineRowAction.deleteUnsent.title))
            #expect(uploads.map(\.status) == [413])
            #expect(messages.isEmpty)
        }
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
