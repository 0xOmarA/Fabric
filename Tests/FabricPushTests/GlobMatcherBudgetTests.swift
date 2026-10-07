import FabricPush
import Testing

/// The iterative glob matcher's wall-clock budget (PN 1.6.2 "Globs"), run by `scripts/test.sh bench` in a
/// release build: timings vary with machine load, so they stay out of the unit suites.
struct GlobMatcherBudgetTests {
    /// Matching cost grows linearly with the value: patterns that make a backtracking matcher explode
    /// (`*a*a*a*a*a*a*b` over a run of `a`, the word-bounded `content.body` search over a long run of words)
    /// take at most six times as long on four times the value, and a 100,000-character body is searched
    /// within 250 ms (ruma and Synapse use regex engines here, Fabric none).
    @Test func globMatcherIsLinear() {
        // Arrange
        let adversarial = GlobPattern("*a*a*a*a*a*a*b")
        let keyword = GlobPattern("ex*ple?")
        let short = String(repeating: "a", count: 25_000)
        let long = String(repeating: "a", count: 100_000)
        let shortBody = String(repeating: "word exa ", count: 25_000 / 9)
        let longBody = String(repeating: "word exa ", count: 100_000 / 9)

        // Act
        let wholeShort = GlobTiming.fastest { adversarial.matches(short, mode: .wholeValue) }
        let wholeLong = GlobTiming.fastest { adversarial.matches(long, mode: .wholeValue) }
        let bodyShort = GlobTiming.fastest { keyword.matches(shortBody, mode: .wordBounded) }
        let bodyLong = GlobTiming.fastest { keyword.matches(longBody, mode: .wordBounded) }

        // Assert
        #expect(wholeShort.result == false && wholeLong.result == false)
        #expect(bodyShort.result == false && bodyLong.result == false)
        #expect(wholeLong.duration < wholeShort.duration * 6, "\(wholeShort.duration) \(wholeLong.duration)")
        #expect(bodyLong.duration < bodyShort.duration * 6, "\(bodyShort.duration) \(bodyLong.duration)")
        #expect(bodyLong.duration < .milliseconds(250), "\(bodyLong.duration) \(wholeLong.duration)")
    }
}

/// Timing of a closure.
private enum GlobTiming {
    /// The fastest of five runs of `body`, with its result; the minimum filters out runs slowed by other work.
    static func fastest(_ body: () -> Bool) -> TimedResult {
        let clock = ContinuousClock()
        let runs = (0..<5).map { _ in
            let start = clock.now
            let result = body()
            return TimedResult(result: result, duration: clock.now - start)
        }
        return runs.min { $0.duration < $1.duration } ?? TimedResult(result: body(), duration: .seconds(3_600))
    }
}

/// A result with how long it took.
private struct TimedResult {
    /// The closure's result.
    let result: Bool
    /// The time it took.
    let duration: Duration
}
