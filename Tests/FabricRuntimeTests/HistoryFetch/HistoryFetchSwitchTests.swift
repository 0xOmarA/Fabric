import FabricAccount
import FabricCore
import FabricRuntime
import FabricTestScratchTesting
import FabricTestTime
import Testing

/// The history sync's switch (`HistoryFetchChoice`): on as production ships (owner 2026-11-22), off in a test or test
/// copy that does not turn it on, where the app's owner starts no fetch at all.
@Suite(.scratchDirectory)
struct HistoryFetchSwitchTests {
    /// Off (a test's default): once the app owns its account and every clock settled, no fetch task is parked and no fetch timer waits; on,
    /// the owner's fetch is parked among its loops. Fails if the fetch ran whatever the switch said, or never ran.
    @Test(arguments: [HistoryFetchChoice.suiteDefault, .on])
    func theOwnerStartsTheFetchOnlyWhenTheSwitchIsOn(choice: HistoryFetchChoice) async throws {
        // Arrange
        let time = ManualTimeSource()
        let unit = try await RuntimeUnit.make(role: .app, time: time.timeSource, historyFetch: choice)
        let account = try await unit.signIn()
        let runtime = try unit.processRuntime()
        let recorder = OwnershipRecorder(runtime.coordinator, account: account.key)
        let running = time.activity.root("test.process") { await runtime.run() }
        await recorder.waitForOwning()

        // Act
        await time.settle()
        let parked = Set(time.activity.snapshot?.parked ?? [])
        let timers = time.sleepers.filter { $0.label?.hasPrefix("historyFetch") == true }
        await runtime.quit(.terminating)
        await running.value

        // Assert
        #expect(HistoryFetchChoice.suiteDefault == .off)
        #expect(parked.contains("owner.historyFetch") == (choice == .on))
        #expect(parked.contains { $0.hasPrefix("historyFetch") } == (choice == .on))
        #expect(timers.isEmpty)
    }

    /// Production runs the sync, a suite's default does not, and a suite's value names the choice. Fails if the shipped
    /// app kept the sync off (what the owner saw on 2026-11-22) or a test copy ran it unasked.
    @Test func aSuiteValueNamesTheChoice() {
        // Arrange
        let values: [String?] = ["on", "off", "yes", nil]

        // Act
        let choices = values.map(HistoryFetchChoice.init(suiteValue:))

        // Assert
        #expect(HistoryFetchChoice.shipped == .on)
        #expect(HistoryFetchChoice.suiteDefault == .off)
        #expect(choices == [.on, .off, nil, nil])
    }
}
