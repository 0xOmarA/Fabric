import FabricCore
import FabricJSON
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Foundation
import Testing

/// The summary's send-queue state (DC 12.3): `failed` when any outgoing item of the room is blocked or failed,
/// `pending` when items exist in other phases only, `empty` without items.
@Suite(.scratchDirectory)
struct SummarySendQueueTests {
    /// Each set of outgoing phases yields the state DC 12.3 prescribes.
    @Test(arguments: SendQueueCase.allCases)
    func outgoingPhasesYieldSendQueueState(_ row: SendQueueCase) async throws {
        // Arrange
        let fixture = try await SummaryFixture.make()
        let room = RoomID.make("queue")
        try await fixture.join(room, state: try SummaryState.room(room))

        // Act
        for (index, phase) in row.phases.enumerated() {
            try await fixture.queue("t\(index)", kind: .message, content: ["msgtype": "m.text", "body": "queued"], phase: phase, in: room)
        }
        try await fixture.touch(.outgoing, scope: .room(room))
        let summary = try await fixture.summary(room)

        // Assert
        #expect(summary?.sendQueue == row.expected, "\(row)")
    }

    /// In-room verification items (a failed one and a queued one) leave the room's send queue empty: the user sees
    /// the flow, not its events, and has no Retry or Cancel for them (CR-W7-9).
    @Test func verificationItemsLeaveTheSendQueueEmpty() async throws {
        // Arrange
        let fixture = try await SummaryFixture.make()
        let room = RoomID.make("queue")
        try await fixture.join(room, state: try SummaryState.room(room))
        let content: JSONValue = ["from_device": "DEVICE", "m.relates_to": ["rel_type": "m.reference", "event_id": "$request"]]

        // Act
        try await fixture.queue("t0", kind: .verification, content: content, phase: 7, in: room)
        try await fixture.queue("t1", kind: .verification, content: content, phase: 1, in: room)
        try await fixture.touch(.outgoing, scope: .room(room))
        let summary = try await fixture.summary(room)

        // Assert
        #expect(summary?.sendQueue == .empty)
    }
}

/// One set of outgoing phases with the state it yields.
enum SendQueueCase: String, CaseIterable, Sendable, CustomStringConvertible {
    /// No outgoing item.
    case none
    /// A queued item.
    case queued
    /// A queued and a sent item.
    case queuedAndSent
    /// A queued and a blocked item.
    case queuedAndBlocked
    /// A sending and a failed item.
    case sendingAndFailed

    /// The case's name.
    var description: String { rawValue }

    /// The phase codes of the room's items (`outgoing.phase`: 1 queued, 4 sending, 5 sent, 6 blocked, 7 failed).
    var phases: [Int64] {
        switch self {
        case .none: []
        case .queued: [1]
        case .queuedAndSent: [1, 5]
        case .queuedAndBlocked: [1, 6]
        case .sendingAndFailed: [4, 7]
        }
    }

    /// The state the summary shows.
    var expected: SendQueueState {
        switch self {
        case .none: .empty
        case .queued, .queuedAndSent: .pending
        case .queuedAndBlocked, .sendingAndFailed: .failed
        }
    }
}
