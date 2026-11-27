import FabricCore
import FabricRuntime
import FabricTestTime
import Synchronization
import Testing

/// What a search waits for when it asks the reading of public rooms not joined for a pass (OWNER-5): never longer than
/// `PublicReadingBoard.searchWait`, and not at all where no reading runs.
struct PublicReadingBoardTests {
    /// No pass answers: the search's wait ends at the budget, still reading, and not a moment before; a round ending later
    /// is the next asker's. Fails if a search waited longer than the budget, or said "read" when nothing was.
    @Test func aSearchWaitsNoLongerThanTheBudget() async {
        // Arrange
        let time = ManualTimeSource()
        let board = PublicReadingBoard(running: true)
        let round = board.ask()
        let answer = Mutex<PublicReadingWait?>(nil)

        // Act
        let waiter = time.activity.root("test.search") {
            let wait = await board.waitForRound(round ?? 0, within: PublicReadingBoard.searchWait, time: time.timeSource)
            answer.withLock { $0 = wait }
        }
        await time.activity.quiescent()
        await time.advance(by: PublicReadingBoard.searchWait - .milliseconds(1))
        await time.activity.quiescent()
        let early = answer.withLock { $0 }
        await time.advance(by: .milliseconds(1))
        await waiter.value
        let late = answer.withLock { $0 }

        // Assert
        #expect(round == 1)
        #expect(early == nil)
        #expect(late == .stillReading)
    }

    /// Where no reading runs (the agent, or the history sync off), a search asks nothing and waits for nothing.
    @Test func noReadingMeansNoAsk() {
        // Arrange
        let board = PublicReadingBoard(running: false)

        // Act
        let round = board.ask()

        // Assert
        #expect(round == nil)
        #expect(board.passesStarted == 0)
    }
}
