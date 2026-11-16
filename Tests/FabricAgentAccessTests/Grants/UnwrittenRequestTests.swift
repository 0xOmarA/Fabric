import FabricAccount
import FabricAgentAccess
import FabricCore
import FabricTestTime
import Testing

/// An unapproved program's access request whose row could not be written, or whose row was gone when it was refreshed
/// (agent access 4.4 step 2): the next call of the program writes the row again, instead of answering from memory for
/// the life of the background part while Settings › Agents has nothing to allow.
@Suite struct UnwrittenRequestTests {
    /// The first call's row write fails; the next call, at once, writes the row again, and a call after that, with the
    /// row written, answers from memory with no write.
    @Test(.timeLimit(.minutes(1)))
    func aRequestRowThatWasNotWrittenIsWrittenAtTheNextCall() async throws {
        // Arrange
        let time = ManualTimeSource()
        let sink = RecordingRequests()
        sink.failNext([true])
        let calls = UnapprovedCalls(time: time.timeSource, sink: sink)
        let client = AccessWorld.measured("unwritten")

        // Act
        _ = await calls.admit(client, declaredName: nil, connection: 1)
        _ = await calls.admit(client, declaredName: nil, connection: 1)
        _ = await calls.admit(client, declaredName: nil, connection: 1)
        let writes = sink.recorded

        // Assert
        #expect(writes.count == 2)
        #expect(writes.allSatisfy { if case .recorded = $0 { true } else { false } })
    }

    /// The row is written, and 10 minutes later its refresh finds no row (the store dropped it): the call after that
    /// writes the row again.
    @Test(.timeLimit(.minutes(1)))
    func aRequestRowThatWasGoneAtItsRefreshIsWrittenAgain() async throws {
        // Arrange
        let time = ManualTimeSource()
        let sink = RecordingRequests()
        let calls = UnapprovedCalls(time: time.timeSource, sink: sink)
        let client = AccessWorld.measured("dropped")
        _ = await calls.admit(client, declaredName: nil, connection: 1)
        await time.advance(by: AccessLimits.requestRefresh)
        sink.failNext([true])

        // Act
        _ = await calls.admit(client, declaredName: nil, connection: 1)
        _ = await calls.admit(client, declaredName: nil, connection: 1)
        let kinds = sink.recorded.map { write -> String in
            switch write {
            case .recorded: "record"
            case .touched: "touch"
            }
        }

        // Assert
        #expect(kinds == ["record", "touch", "record"])
    }
}
