import AppKit
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricProtocol
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// Cancel Upload through the app as it ships (DESIGN.md 3.11.8, DC 12.7): Alice sends a file from the composer's Add ›
/// Files… while the proxy holds its upload request, whose whole body it has already read (parked on the listener's
/// virtual clock), and chooses Cancel Upload on its row only once the proxy holds it. Every byte of the file has left
/// the app, so the server may keep it whatever the app does now: the row turns into the quiet notice that the file may
/// already have been uploaded, and when the proxy then lets the upload through (the server stores the file), neither
/// tuwunel nor Bob's nio ever holds a message from Alice: the cancelled send never posts its event.
///
/// The app decides "may already have been uploaded" from the bytes its connection wrote, as URL loading counts them
/// (`countOfBytesSent`), not from the progress reports that reach it later on URL loading's queue. On reports alone the
/// same run ended either way (the row gone without a word while the server stored the file, or the notice) as the
/// report came before or after the cancel (2026-11-13: 30 of 30 one way on one checkout, 15 of 17 the other in the
/// lead's runs).
///
/// Breakage (recorded 2026-11-13): without the row's Cancel Upload, the test stops at "Cancel Upload is not offered".
@MainActor
@Suite(.serialized, .scratchDirectory)
struct CancelUploadCapabilityTests {
    /// How long the proxy keeps the upload before forwarding it: far beyond what any settle moves the clock.
    static let uploadPause = Duration.seconds(3600)

    /// The proxy holds the whole upload when Alice cancels it: the row says the file may already have been uploaded,
    /// and once the upload ends no message from Alice reaches tuwunel or nio.
    @Test func cancelUploadInFlightNeverPostsTheMessage() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob", extensions: CapabilityServer.mediaExtensions)
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Files", members: [alice])
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.open(room)
            _ = try await app.listener.addRule(ProxyMatch(path: "^/_matrix/media/v3/upload"), .delay(Self.uploadPause, at: .request))
            let file = try MediaCapabilityTests.write(FilesCapabilityTests.notes, named: "notes.txt")
            try await app.attach([file], photos: false)
            try await app.pressReturn()
            try await app.settle("the upload in flight") {
                (try? app.uploadEcho()).map { if case .uploading = $0.phase { true } else { false } } == true
            }
            let before: ProxyPending = try await app.listener.awaitPending(.parked, .atLeast(1))
            let parkedBefore: Int = before.parked

            // Act
            try await app.performOnUpload(.cancelUpload)
            try await app.settle("the cancelled row turned into the notice") { Self.saysMayBeUploaded((try? app.uploadEcho())?.phase) }
            /* Let the upload through now, as a slow network would finish it: the cancelled send must still never post. */
            try await app.listener.advanceClock(by: Self.uploadPause)
            let uploads: [ProxyLogEntry] = try await app.listener.finishedLog { entry in entry.path.hasPrefix("/_matrix/media/v3/upload") }
            try await app.settle("the app at rest after the upload ended") { true }

            // Assert
            let messages: [CapabilityRoomEvent] = try await scenario.server.contentHistory(of: room, as: bob.account)
            let received: [CapabilityRoomEvent] = try await bob.roomEvents(in: room)
            let stored: Int = messages.filter { event in event.type == "m.room.message" && event.sender == alice.userID }.count
            let delivered: Int = received.filter { event in event.type == "m.room.message" && event.sender == alice.userID }.count
            let echoes: [OutgoingPhase] = try app.window.timeline.displayed.compactMap { item in
                if case .outgoing(let echo) = item.content { echo.phase } else { nil }
            }
            #expect(parkedBefore >= 1)
            #expect(uploads.map(\.status) == [200])
            #expect(stored == 0)
            #expect(delivered == 0)
            #expect(echoes.count == 1)
            #expect(Self.saysMayBeUploaded(echoes.first))
        }
    }
}

extension CancelUploadCapabilityTests {
    /// Whether `phase` is the notice of a file that may already have been uploaded into a room that is not encrypted.
    static func saysMayBeUploaded(_ phase: OutgoingPhase?) -> Bool {
        guard case .withdrawn(let left) = phase else {
            return false
        }
        return left.reach == .possiblyFile && left.protection == .readable
    }
}

extension CapabilityApp {
    /// The echo of the file the shown room's timeline is sending; nil once it is gone.
    func uploadEcho() throws -> OutgoingEchoItem? {
        try window.timeline.displayed.lazy.compactMap { item -> OutgoingEchoItem? in
            if case .outgoing(let echo) = item.content, echo.media != nil { echo } else { nil }
        }.first
    }

    /// Takes `action` on the row of the file the shown room is sending, through the row's own actions (the message
    /// menu's and VoiceOver's).
    func performOnUpload(_ action: TimelineRowAction) async throws {
        let timeline = try window.timeline
        guard let row = timeline.displayed.firstIndex(where: { item in
            if case .outgoing(let echo) = item.content { echo.media != nil } else { false }
        }), let view = timeline.table.rowView(atRow: row, makeIfNecessary: true) as? TimelineRowView
        else {
            throw CapabilityFailure.notShown("the uploading file's row")
        }
        let offered = view.accessibilityCustomActions() ?? []
        guard let custom = offered.first(where: { $0.name == action.title }), let handler = custom.handler else {
            throw CapabilityFailure.rested("\(action.title) is not offered", report: "the row offers \(offered.map(\.name))")
        }
        await act { _ = handler() }
    }
}
