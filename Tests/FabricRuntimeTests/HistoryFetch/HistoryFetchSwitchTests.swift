import FabricAccount
import FabricCore
import FabricRuntime
import FabricTestScratchTesting
import FabricTestTime
import Testing

/// The history fetch's switch (`HistoryFetchChoice`, the lead's decision of 2026-11-17 13:02): off as production ships,
/// the app's owner starts no fetch at all; turned on by a test, it does.
@Suite(.scratchDirectory)
struct HistoryFetchSwitchTests {
    /// Off: once the app owns its account and every clock settled, no fetch task is parked and no fetch timer waits; on,
    /// the owner's fetch is parked among its loops. Fails if the fetch ran whatever the switch said, or never ran.
    @Test(arguments: [HistoryFetchChoice.shipped, .on])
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
        #expect(HistoryFetchChoice.shipped == .off)
        #expect(parked.contains("owner.historyFetch") == (choice == .on))
        #expect(parked.contains { $0.hasPrefix("historyFetch") } == (choice == .on))
        #expect(timers.isEmpty)
    }

    /// A suite's value names the choice; anything else leaves production's.
    @Test func aSuiteValueNamesTheChoice() {
        // Arrange
        let values: [String?] = ["on", "off", "yes", nil]

        // Act
        let choices = values.map(HistoryFetchChoice.init(suiteValue:))

        // Assert
        #expect(choices == [.on, .off, nil, nil])
    }
}
