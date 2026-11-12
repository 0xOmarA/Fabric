// `LogTap` exists in debug builds only (backbone 7.6), so its tests do too: the release build of the report suites
// (`scripts/test.sh report`) compiles every test target without it.
#if DEBUG
@testable import FabricCore
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Synchronization
import Testing
import os

/// The logging facade's two outputs (backbone 7.1, 7.2, 7.6; BB-A17): a `LogTap` hears every emission of the process
/// while it listens, with every value in full, its level, category and the crash world of the emitting task; the
/// unified log gets each value under its own privacy, a message's shape never weakening one. Every test picks out its
/// own emissions by a fresh nonce, since a tap also hears the tests running beside it.
@Suite(.scratchDirectory)
struct LogTapTests {
    /// One emission at each level, each with a public, a redacted, a hashed and an `.auto` value, reaches the tap once,
    /// in order, with its level, its category and every value written out, the private ones included, and with the text
    /// the unified log shows in clear, each hidden value as `<private>` or `<mask.hash>`.
    @Test func everyLevelReachesTheTapWithItsCategoryAndEveryValueInFull() async {
        // Arrange
        let nonce = UUID().uuidString
        let secret = "secret-\(nonce)"
        let hashed = "@alice-\(nonce):example.org"

        // Act
        let records = await LogTap.listen { tap in
            Log.crypto.debug("debug \(nonce, privacy: .public) \(secret, privacy: .private) \(hashed, privacy: .private(mask: .hash)) \(7)")
            Log.crypto.info("info \(nonce, privacy: .public) \(secret, privacy: .private)")
            Log.sync.notice("notice \(nonce, privacy: .public) \(hashed, privacy: .private(mask: .hash))")
            Log.store.error("error \(nonce, privacy: .public) \(secret)")
            Log.ownership.fault("fault \(nonce, privacy: .public) \(true)")
            return tap.records.filter { $0.text.contains(nonce) }
        }

        // Assert
        #expect(
            records == [
                LogRecord(
                    level: .debug, category: .crypto, text: "debug \(nonce) \(secret) \(hashed) 7", publicText: "debug \(nonce) <private> <mask.hash> 7",
                    origin: .outsideAnyCrashWorld),
                LogRecord(
                    level: .info, category: .crypto, text: "info \(nonce) \(secret)", publicText: "info \(nonce) <private>", origin: .outsideAnyCrashWorld),
                LogRecord(
                    level: .notice, category: .sync, text: "notice \(nonce) \(hashed)", publicText: "notice \(nonce) <mask.hash>", origin: .outsideAnyCrashWorld),
                LogRecord(
                    level: .error, category: .store, text: "error \(nonce) \(secret)", publicText: "error \(nonce) <private>", origin: .outsideAnyCrashWorld),
                LogRecord(level: .fault, category: .ownership, text: "fault \(nonce) true", publicText: "fault \(nonce) true", origin: .outsideAnyCrashWorld),
            ])
    }

    /// The five levels in rising weight, each written to the unified log as its own type: `debug` and `info` as the
    /// types the unified log does not keep by default, `notice` as its default type, `error` and `fault` as theirs.
    @Test func eachLevelIsWrittenAsTheUnifiedLogTypeOfItsWeight() {
        // Arrange
        let levels = LogLevel.allCases

        // Act
        let types = levels.map(\.osType.rawValue)

        // Assert
        #expect(levels == [.debug, .info, .notice, .error, .fault])
        #expect(levels == levels.sorted())
        #expect(types == [OSLogType.debug, .info, .default, .error, .fault].map(\.rawValue))
    }

    /// A message evaluates none of its values when it is built, so a level nobody reads costs no string, and each value
    /// once when it is rendered; an emission a tap hears renders its message once for the tap and the unified log
    /// together.
    @Test func aMessageEvaluatesEachValueOnlyWhenRenderedAndOnce() async {
        // Arrange
        let nonce = UUID().uuidString
        let counter = EvaluationCounter()
        let message: LogMessage = "lazy \(counter.next("a"), privacy: .public) \(counter.next("b"), privacy: .private)"
        let built = counter.count

        // Act
        let rendered = message.rendered()
        let afterRender = counter.count
        let heard = await LogTap.listen { tap in
            Log.sync.notice("emitted \(nonce, privacy: .public) \(counter.next("c"), privacy: .public)")
            return tap.records.filter { $0.text.contains(nonce) }.map(\.text)
        }

        // Assert
        #expect(built == 0)
        #expect(rendered.fullText == "lazy a1 b2")
        #expect(afterRender == 2)
        #expect(heard == ["emitted \(nonce) c3"])
        #expect(counter.count == 3)
    }

    /// A tap hears only what is emitted while its body runs: nothing from before `listen`, nothing after it returned.
    @Test func aTapHearsNothingBeforeItListensOrAfterItsBodyReturns() async {
        // Arrange
        let nonce = UUID().uuidString
        Log.platform.notice("before \(nonce, privacy: .public)")

        // Act
        let tap = await LogTap.listen { tap in
            Log.platform.notice("during \(nonce, privacy: .public)")
            return tap
        }
        Log.platform.notice("after \(nonce, privacy: .public)")

        // Assert
        #expect(tap.records.filter { $0.text.contains(nonce) }.map(\.text) == ["during \(nonce)"])
    }

    /// An emission inside a crash scope, from the scoped task and from a child task it starts, names the scope's world;
    /// one outside every scope names none, so a rig counts the emissions of its own members.
    @Test func recordsNameTheCrashWorldOfTheEmittingTask() async throws {
        // Arrange
        let world = try TestScratch.newFolder(named: "world")
        let nonce = UUID().uuidString

        // Act
        let origins = await LogTap.listen { tap in
            await CrashPoints.withScope(CrashScope(world: world)) {
                Log.store.info("scoped \(nonce, privacy: .public)")
                await Task { Log.store.info("child \(nonce, privacy: .public)") }.value
            }
            Log.store.info("outside \(nonce, privacy: .public)")
            return tap.records.filter { $0.text.contains(nonce) }.map(\.origin)
        }

        // Assert
        #expect(origins == [.crashWorld(world.standardizedFileURL), .crashWorld(world.standardizedFileURL), .outsideAnyCrashWorld])
    }

    /// `.auto` shows numbers and Booleans and redacts strings and other values, as `os.Logger` does; an explicit
    /// privacy wins over it.
    @Test func autoPrivacyShowsNumbersAndBooleansAndRedactsEverythingElse() {
        // Arrange
        let text = "words"
        let duration = Duration.seconds(3)
        let message: LogMessage = "\(42) \(2.5) \(false) \(text) \(duration) \(text, privacy: .public) \(17, privacy: .private)"

        // Act
        let masks = message.rendered().segments.filter { $0.text != " " }.map(\.mask)

        // Assert
        #expect(masks == [.none, .none, .none, .redacted, .redacted, .none, .redacted])
    }

    /// The unified log's shape keeps each hidden value under its own mask and every text between them public; a third
    /// hidden value and everything after the second is joined into the second as one redacted value, never shown.
    @Test func theUnifiedLogShapeKeepsEachHiddenValueUnderItsOwnMask() {
        // Arrange
        let room = "!room:example.org"
        let reason = "server said no"
        let messages: [LogMessage] = [
            "plain \(3) rooms",
            "room \(room, privacy: .private(mask: .hash)) degraded at \(4)",
            "failed: \(reason, privacy: .private)",
            "room \(room, privacy: .private(mask: .hash)) refused: \(reason, privacy: .private).",
            "a \(room, privacy: .private(mask: .hash)) b \(room, privacy: .private(mask: .hash)) c \(reason, privacy: .private(mask: .hash)) d",
        ]

        // Act
        let shapes = messages.map { UnifiedLogShape($0.rendered()) }

        // Assert
        #expect(
            shapes.map(\.head) == ["plain 3 rooms", "room ", "failed: ", "room ", "a "])
        #expect(
            shapes.map(\.hidden) == [
                [],
                [HiddenLogValue(text: room, mask: .hashed, tail: " degraded at 4")],
                [HiddenLogValue(text: reason, mask: .redacted, tail: "")],
                [HiddenLogValue(text: room, mask: .hashed, tail: " refused: "), HiddenLogValue(text: reason, mask: .redacted, tail: ".")],
                [HiddenLogValue(text: room, mask: .hashed, tail: " b "), HiddenLogValue(text: "\(room) c \(reason)", mask: .redacted, tail: " d")],
            ])
    }
}

/// Counts the values a message evaluated: each call returns its label with the running count.
private final class EvaluationCounter: Sendable {
    /// How many values were evaluated.
    private let evaluated = Mutex(0)

    /// The count so far.
    var count: Int { evaluated.withLock { $0 } }

    /// `label` and the count after this evaluation.
    func next(_ label: String) -> String {
        label + String(evaluated.withLock { count in
            count += 1
            return count
        })
    }
}
#endif
