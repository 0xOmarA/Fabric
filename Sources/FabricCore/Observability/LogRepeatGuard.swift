#if DEBUG
    internal import Foundation
    internal import Synchronization

    /// Debug builds only: a loop that logs the same line without waiting, stopped by name in a test process (backbone
    /// 7.1). In a process that runs tests, every Fabric emission is counted under its category and its public text with
    /// each run of digits made one `#` (`LogRepeatCounter.key`), so lines that differ only in a number (a delay, a
    /// count) count as one message, while lines that name different things (a request's trace) count apart. A message
    /// emitted more than `limit` times within `window` of wall time is a loop that does not wait: the process writes the
    /// message, its count and the emitting thread's stack to its standard error and exits with status 70, as a test
    /// process does when the font server never answers. The run fails there, naming the message and the code that logs
    /// it, rather than the loop burning a core and pushing every other line out of the system log until the runner's
    /// watchdog or a person stops it. No healthy path logs one message thousands of times in ten seconds.
    ///
    /// The window is measured on the wall clock on purpose: the burn is what is caught, and a test's manual clock does not
    /// move while a loop that ignores it turns. Outside a test process nothing is counted.
    enum LogRepeatGuard {
        /// More emissions of one message than this within `window` stop the test process. Measured 2026-11-13 over that
        /// day's test runs (1.85 million Fabric lines of 4,865 test processes): the most one message reached in 10 s of
        /// legitimate work was 1,039 (store ownership taken by a process running many capability tests at once), and the
        /// loops that did not wait reached 49,916 to 201,205; 5,000 sits nearly five times above the one and ten times
        /// below the other.
        static let limit = 5_000
        /// The span over which a message's emissions are counted.
        static let window = Duration.seconds(10)
        /// Whether this process runs tests: the processes the guard watches. SwiftPM's `swiftpm-testing-helper` and Xcode's
        /// `xctest` load the test bundle themselves, so `Bundle.allBundles` does not list it in every test process; the
        /// process's own name, an argument naming an `.xctest` bundle, or a listed one each says so.
        static let watching = testProcess(
            named: ProcessInfo.processInfo.processName, arguments: ProcessInfo.processInfo.arguments,
            bundles: Bundle.allBundles.map(\.bundlePath))

        /// Whether a process named `name`, started with `arguments`, with `bundles` loaded, runs tests.
        static func testProcess(named name: String, arguments: [String], bundles: [String]) -> Bool {
            ["swiftpm-testing-helper", "xctest"].contains(name) || arguments.contains { $0.contains(".xctest") }
                || bundles.contains { $0.hasSuffix(".xctest") }
        }

        /// Where the guard's wall-clock readings count from.
        private static let origin = ContinuousClock.now
        /// Each message's emissions in its current window.
        private static let counter = Mutex(LogRepeatCounter(limit: limit, window: window))

        /// Counts one emission of `text` (its public text) in `category` and stops the test process once the message spun.
        static func count(_ category: LogCategory, text: String) {
            guard watching else {
                return
            }
            let key = LogRepeatCounter.key(category, text)
            let now = origin.duration(to: ContinuousClock.now)
            guard let emissions = counter.withLock({ $0.count(key, at: now) }) else {
                return
            }
            let report =
                "test process: a log message repeated \(emissions) times within \(window), a loop that does not wait: \(key)\n"
                + "the emitting thread's stack:\n" + Thread.callStackSymbols.joined(separator: "\n") + "\n"
            _ = write(report, to: FileHandle.standardError)
            exit(70)
        }

        /// Writes `report` to `handle`; whether it was written. The guard may trip in a test process whose runner has
        /// ended and closed the reading end of its standard error (2026-11-15: a cancelled run's test process went on
        /// alone): `FileHandle.write(_:)` raises there, and the uncaught exception aborts the process with a crash report
        /// instead of the exit with status 70. The throwing write reports the failure, and the guard exits all the same.
        static func write(_ report: String, to handle: FileHandle) -> Bool {
            do {
                try handle.write(contentsOf: Data(report.utf8))
                return true
            } catch {
                return false
            }
        }
    }

    /// The counts behind `LogRepeatGuard`: each message's emissions within a window that starts at its first emission
    /// and starts again at the first one after it ends.
    struct LogRepeatCounter {
        /// More emissions of one message than this within `window` are a spin.
        let limit: Int
        /// The span over which a message's emissions are counted.
        let window: Duration
        /// Each message's emissions in its current window.
        private var counts: [String: MessageCount] = [:]

        /// A counter that trips past `limit` emissions within `window`.
        init(limit: Int, window: Duration) {
            self.limit = limit
            self.window = window
        }

        /// The message `text` of `category` counts as: its text with each run of digits, and of the dots between them, one
        /// `#`, so "again in 12.3 s" and "again in 274.96 s" are one message and two requests' traces are two.
        static func key(_ category: LogCategory, _ text: String) -> String {
            var key = category.rawValue + ": "
            var inNumber = false
            for character in text {
                if character.isASCII, character.isNumber || (inNumber && character == ".") {
                    if !inNumber {
                        key.append("#")
                        inNumber = true
                    }
                } else {
                    key.append(character)
                    inNumber = false
                }
            }
            return key
        }

        /// Counts one emission of `key` at `now` (time since any fixed origin); the emissions in its window once they passed
        /// the limit, else nil.
        mutating func count(_ key: String, at now: Duration) -> Int? {
            var count = counts[key] ?? MessageCount(start: now, emissions: 0)
            if now - count.start > window {
                count = MessageCount(start: now, emissions: 0)
            }
            count.emissions += 1
            counts[key] = count
            return count.emissions > limit ? count.emissions : nil
        }
    }

    /// One message's emissions since `start`.
    private struct MessageCount {
        /// When the window began.
        let start: Duration
        /// The emissions in it.
        var emissions: Int
    }
#endif
