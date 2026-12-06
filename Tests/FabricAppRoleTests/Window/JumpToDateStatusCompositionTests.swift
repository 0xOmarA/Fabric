import AppKit
import FabricAPI
import FabricAccount
import FabricAppRole
import FabricComponents
import FabricCore
import FabricPresentation
import FabricRuntime
import FabricStore
import FabricStrings
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import FabricUI
import Foundation
import Testing

/// Jump to Date says what it is doing in the transcript, as a jump to a linked message does (C-164): while the server
/// looks the day up, the transcript says so; when it fails, it says so there, with Try Again, which asks for that day
/// again; nothing hides the wait and no one-button message replaces it.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct JumpToDateStatusCompositionTests {
    /// The prefix of the server's day look-up for the window's first room.
    static let lookUp = "/_matrix/client/v1/rooms/!room0:fabric.test/timestamp_to_event"

    /// A day's look-up held by the server shows as a status in the transcript once it has run the grace a cold read gives
    /// (`jumpLoadingGrace`); refused, it says the jump failed with Try Again, and Try Again asks the server for the same
    /// day once more.
    @Test func aDayBeingLookedUpShowsInTheTranscriptAndItsFailureOffersTryAgain() async throws {
        // Arrange
        let facts = try ReportConversationCompositionTests.facts(ReportConversationCompositionTests.tuwunel)
        let open = try await OpenWindow.launch(rooms: 1, messages: 3) { scene, account in
            try await scene.writeAsOwner(of: account.key, projections: false) { txn throws(StoreFailure) in
                try ServerFactsRecord.record(facts, in: &txn)
            }
        }
        await open.scene.settle { open.session.capabilities.current.versions == facts.versions }
        try await open.showRoomWithRows(open.rooms[0])
        let timeline: TimelineViewController = open.window.timeline
        let model = try #require(timeline.model)
        let status: TimelineJumpStatusView = timeline.jumpStatus
        open.scene.transport.hold(.get, under: Self.lookUp)
        let day = Date(timeIntervalSince1970: 1_700_000_000)

        // Act
        model.focus(at: day, direction: .forward)
        await open.scene.transport.waitForRequests(1, .get, prefix: Self.lookUp)
        await open.scene.settle { status.status == TimelineJumpStatus.loading }
        let hiddenWithinGrace = status.isHidden
        await open.scene.time.advance(by: TimelineViewController.jumpLoadingGrace)
        await open.scene.settle { !status.isHidden }
        let waiting = (shown: !status.isHidden, words: status.label.stringValue, retry: !status.retry.isHidden)
        let held = try #require(open.scene.transport.paths(.get, prefix: Self.lookUp).first)
        open.scene.transport.answer(.get, pathPrefix: Self.lookUp, status: 403, body: #"{"errcode":"M_FORBIDDEN","error":"no"}"#)
        open.scene.transport.answerOnce(.get, held, status: 403, body: #"{"errcode":"M_FORBIDDEN","error":"no"}"#)
        await open.scene.settle { status.status == TimelineJumpStatus.failed }
        let failed = (shown: !status.isHidden, words: status.label.stringValue, retry: !status.retry.isHidden, jump: model.dateJump)
        status.retry.performClick(nil)
        await open.scene.transport.waitForRequests(2, .get, prefix: Self.lookUp)
        let asked = open.scene.transport.paths(.get, prefix: Self.lookUp).count
        let said = open.scene.prompts.informations
        await open.close()

        // Assert
        #expect(hiddenWithinGrace)
        #expect(waiting.shown && !waiting.retry && !waiting.words.isEmpty, "\(waiting)")
        #expect(failed.shown && failed.retry && !failed.words.isEmpty, "\(failed)")
        #expect(asked >= 2, "\(asked)")
        #expect(said.isEmpty, "\(said)")
    }

    /// A jump that lands on a message the transcript already holds, far above the newest one, scrolls it to the middle
    /// of the pane, as Slack's Jump to menu does.
    @Test func aJumpToALoadedMessageScrollsItIntoView() async throws {
        // Arrange
        let facts = try ReportConversationCompositionTests.facts(ReportConversationCompositionTests.tuwunel)
        let open = try await OpenWindow.launch(rooms: 1, messages: 40) { scene, account in
            try await scene.writeAsOwner(of: account.key, projections: false) { txn throws(StoreFailure) in
                try ServerFactsRecord.record(facts, in: &txn)
            }
        }
        await open.scene.settle { open.session.capabilities.current.versions == facts.versions }
        try await open.showRoomWithRows(open.rooms[0])
        let timeline: TimelineViewController = open.window.timeline
        let model = try #require(timeline.model)
        let first = TimelineRowID.item(.event(try EventId("$m0-0:fabric.test")))
        let visible = { timeline.table.visibleRect }
        let shown = { timeline.table.rect(ofRow: timeline.displayed.firstIndex { $0.id == first } ?? -1) }
        let before = visible().intersects(shown())
        open.scene.transport.answer(
            .get, pathPrefix: Self.lookUp, status: 200, body: #"{"event_id":"$m0-0:fabric.test","origin_server_ts":1700000100000}"#)

        // Act
        model.focus(at: Date(timeIntervalSince1970: 1_700_000_000), direction: .forward)
        await open.scene.settle { model.dateLanding != nil && visible().intersects(shown()) }
        let after = visible().intersects(shown())
        let landing = model.dateLanding
        await open.close()

        // Assert
        #expect(!before)
        #expect(landing?.event == (try EventId("$m0-0:fabric.test")))
        #expect(after)
    }
}
