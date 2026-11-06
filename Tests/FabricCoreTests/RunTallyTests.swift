import FabricCore
import Testing

/// `RunTally` (backbone 6.4, CR-W13-145): it counts the runs and steps of each key only between `start()` and `stop()`,
/// builds no key outside a recording, belongs to one census and never enters a snapshot. Every check reads the tally
/// after the reports returned: no test reads or waits on real time.
struct RunTallyTests {
    /// Reports before `start()` and after `stop()` are dropped without building their key; those in between count each
    /// key's runs and steps, and a new `start()` begins from nothing.
    @Test func onlyReportsBetweenStartAndStopCountAndIdleReportsBuildNoKey() {
        // Arrange
        let tally = ResourceCensus(activity: .untracked).tally(CensusName("sqlite.runs"))
        var keysBuilt = 0
        let key: (String) -> () -> String = { text in
            {
                keysBuilt += 1
                return text
            }
        }
        tally.started(key("SELECT 0"))

        // Act
        tally.start()
        tally.started(key("SELECT 1"))
        tally.ended(steps: 4, key("SELECT 1"))
        tally.started(key("SELECT 1"))
        tally.ended(steps: 3, key("SELECT 1"))
        tally.started(key("SELECT 2"))
        let reading = tally.reading
        let stopped = tally.stop()
        tally.started(key("SELECT 3"))
        tally.ended(steps: 9, key("SELECT 3"))
        tally.start()
        let restarted = tally.reading

        // Assert
        #expect(stopped == ["SELECT 1": RunCount(runs: 2, steps: 7), "SELECT 2": RunCount(runs: 1, steps: 0)])
        #expect(reading == stopped)
        #expect(keysBuilt == 5)
        #expect(restarted.isEmpty)
        #expect(tally.stop().isEmpty)
    }

    /// Every site that names the same tally shares it, another census's tally of the same name is its own, and
    /// recording runs leaves the census's snapshot without a difference.
    @Test func aTallyBelongsToItsCensusAndNeverEntersASnapshot() throws {
        // Arrange
        let census = ResourceCensus(activity: .untracked)
        let other = ResourceCensus(activity: .untracked)
        let before = census.snapshot()

        // Act
        census.tally(CensusName("sqlite.runs")).start()
        census.tally(CensusName("sqlite.runs")).started { "SELECT 1" }
        other.tally(CensusName("sqlite.runs")).start()

        // Assert
        #expect(census.tally(CensusName("sqlite.runs")).reading == ["SELECT 1": RunCount(runs: 1, steps: 0)])
        #expect(other.tally(CensusName("sqlite.runs")).reading.isEmpty)
        #expect(try census.snapshot().difference(from: before).isEmpty)
    }
}
