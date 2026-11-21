import AppKit
import FabricComponents
import FabricCore
import FabricPresentation
import FabricStore
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// A link to a message of a joined room whose timeline Fabric never loaded (the B7 and I2 shape), followed through the
/// production timeline view against real servers, tuwunel and Synapse: Alice's store holds only the 20 newest of the
/// room's 120 messages, the view opens at message 40, Fabric fetches it with `/context` through the real pagination
/// controller, and the message is on screen, and stays there while the history around it fills.
@Suite(.scratchDirectory)
struct TimelineJumpServerTests {
    /// The linked message lands on screen on each server.
    @Test(arguments: [HomeserverKind.tuwunel, .synapse])
    func linkToAMessageOfARoomNeverLoadedLandsOnIt(_ homeserver: HomeserverKind) async throws {
        try await NetFixture.with(homeserver: homeserver) { net in
            // Arrange
            let parts = try await HistoryParts.make(net: net)
            let room = try await net.createRoom(name: "vault")
            var sent: [String] = []
            for index in 1...120 {
                sent.append(try await net.sendText("vault \(index)", to: room))
            }
            try await parts.syncer.sync(limit: 20)
            let target = sent[39]

            // Act
            let landed = await LinkFollow.run(parts: parts, account: net.account, me: net.alice.userID, room: room, target: try EventId(target))

            // Assert
            #expect(landed.statusWhileFetching != .failed)
            #expect(landed.offset.map { $0 >= 0 && $0 < landed.height } == true)
            #expect(landed.offsetAfterFilling == landed.offset)
            #expect(landed.status == .hidden)
        }
    }
}

/// Where the linked message showed.
struct LinkLanding: Sendable {
    /// The status the transcript showed before the message did.
    let statusWhileFetching: TimelineJumpStatus
    /// The message's offset from the viewport's top when it first showed.
    let offset: CGFloat?
    /// Its offset once the history around it stopped loading.
    let offsetAfterFilling: CGFloat?
    /// The viewport's height.
    let height: CGFloat
    /// The status at the end.
    let status: TimelineJumpStatus
}

/// Opens the room at the linked message in the production view and waits for it.
@MainActor
enum LinkFollow {
    /// Opens `room` at `target` over `parts` and runs frames until it shows, then until the history near it is filled.
    static func run(parts: HistoryParts, account: AccountKey, me: UserId, room: RoomId, target: EventId) async -> LinkLanding {
        let harness = TimelineUIHarness(
            readers: parts.readers, feed: parts.feed, pagination: PaginationSource(parts.controller), account: account, me: me, room: room, anchor: .around(target))
        defer { harness.close() }
        var fetching = TimelineJumpStatus.hidden
        await harness.run {
            if harness.timeline.jumpStatus.status != .hidden {
                fetching = harness.timeline.jumpStatus.status
            }
            return harness.offset(ofEvent: target.rawValue) != nil || harness.timeline.jumpStatus.status == .failed
                || harness.timeline.jumpStatus.status == .notFound
        }
        let offset = harness.offset(ofEvent: target.rawValue)
        await harness.run {
            let loading = if case .loading = harness.model.backward { true } else { false }
            return !loading && harness.timeline.gapRequestsInFlight == 0 && harness.model.queryTasks <= 1
                    && !harness.timeline.isPreparingRows && harness.scheduler.state == .paused
        }
        return LinkLanding(
            statusWhileFetching: fetching, offset: offset, offsetAfterFilling: harness.offset(ofEvent: target.rawValue),
            height: harness.clip?.bounds.height ?? 0, status: harness.timeline.jumpStatus.status)
    }
}
