import FabricAccount
import FabricCore
import FabricStore
import FabricTestScratchTesting
import FabricTestTime
import Foundation
import Synchronization
import Testing

/// The Keychain gateway's deadlines on a manual clock (EI 1.6, K2; backbone 3.7): a read blocked on an access dialog
/// waits for its answer on the item's thread as an external wait and for its deadline as a tracked sleep, so the test
/// moves the deadline exactly and reads every outcome after the custodian settled.
@Suite(.scratchDirectory)
struct KeyCustodianDeadlineTests {
    /// Two reads blocked on a dialog share one Keychain call, stay waiting until the launch deadline's last
    /// nanosecond, answer `interactionRequired` exactly at it, and the dialog's late answer is announced so the next
    /// read finds the item.
    @Test func readsBlockedOnADialogAnswerInteractionRequiredExactlyAtTheLaunchDeadline() async throws {
        // Arrange
        let time = ManualTimeSource()
        let fixture = try await CustodyFixture.make(time: time.timeSource)
        let release = DispatchSemaphore(value: 0)
        fixture.keychain.blockReads(until: release)
        let readsBefore = fixture.keychain.counts.reads
        var late = fixture.custodian.lateAnswers().makeAsyncIterator()
        let answers = ReadAnswers()
        for name in ["test.first", "test.second"] {
            time.activity.root(name) {
                answers.append(await fixture.custodian.readSealingItem(fixture.account, deadline: .launch))
            }
        }
        await time.continuous.sleepers(atLeast: 2)

        // Act
        await time.advance(by: .milliseconds(50) - .nanoseconds(1))
        let answeredBeforeTheDeadline = answers.count
        await time.advance(by: .nanoseconds(1))
        let atTheDeadline = answers.all
        release.signal()
        let announced = await late.next()
        let readsWhileBlocked = fixture.keychain.counts.reads - readsBefore
        fixture.keychain.answerNormally()
        let after = await fixture.custodian.readSealingItem(fixture.account, deadline: .launch)

        // Assert
        #expect(answeredBeforeTheDeadline == 0)
        #expect(atTheDeadline.count == 2)
        #expect(atTheDeadline.allSatisfy { if case .unavailable(.interactionRequired) = $0 { true } else { false } })
        #expect(readsWhileBlocked == 1)
        #expect(announced == fixture.account)
        guard case .present(let item) = after else {
            Issue.record("expected the item after the dialog was answered, got \(after)")
            return
        }
        #expect(item.storeID == fixture.storeID)
        #expect(item.watermark == CustodyWatermark(0))
        #expect(fixture.keychain.counts.writes == 0)
    }
}

/// The answers of the reads under test, in the order they came.
private final class ReadAnswers: Sendable {
    /// The answers so far.
    private let answers = Mutex<[SealingItemRead]>([])

    /// None yet.
    init() {}

    /// How many reads answered.
    var count: Int {
        answers.withLock { $0.count }
    }

    /// Every answer so far.
    var all: [SealingItemRead] {
        answers.withLock { $0 }
    }

    /// Records one read's answer.
    func append(_ answer: SealingItemRead) {
        answers.withLock { $0.append(answer) }
    }
}
