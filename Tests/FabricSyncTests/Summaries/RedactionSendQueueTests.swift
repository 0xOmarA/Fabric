import FabricCore
import FabricJSON
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Foundation
import Testing

/// Redactions in the summary's send-queue state (DC 12.3, CR-W14-20): one on its way keeps the room `pending` like any
/// item, a refused one left the room's lane as it was refused and the window's alert reports it, so it neither makes
/// the room `failed` nor keeps it `pending`.
@Suite(.scratchDirectory)
struct RedactionSendQueueTests {
    /// A refused redaction (failed, phase 7) leaves the send queue empty; a queued one (phase 1) reads pending.
    @Test func refusedRedactionLeavesTheSendQueueEmpty() async throws {
        // Arrange
        let fixture = try await SummaryFixture.make()
        let refused = RoomID.make("refused")
        let queued = RoomID.make("queued")
        try await fixture.join(refused, state: try SummaryState.room(refused))
        try await fixture.join(queued, state: try SummaryState.room(queued))

        // Act
        try await fixture.queue("r0", kind: .redaction, content: [:], phase: 7, in: refused)
        try await fixture.queue("r1", kind: .redaction, content: [:], phase: 1, in: queued)
        try await fixture.touch(.outgoing, scope: .room(refused))
        try await fixture.touch(.outgoing, scope: .room(queued))
        let refusedSummary = try await fixture.summary(refused)
        let queuedSummary = try await fixture.summary(queued)

        // Assert
        #expect(refusedSummary?.sendQueue == .empty)
        #expect(queuedSummary?.sendQueue == .pending)
    }
}
