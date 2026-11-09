// `LogTap` exists in debug builds only (backbone 7.6), so its tests do too: the release build of the report suites
// (`scripts/test.sh report`) compiles every test target without it.
#if DEBUG
@testable import FabricCore
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// The logging facade's two outputs (backbone 7.1, 7.2, 7.6; BB-A17): a `LogTap` hears every emission of the process
/// while it listens, with every value in full, its level, category and the crash world of the emitting task; the
/// unified log gets each value under its own privacy, a message's shape never weakening one. Every test picks out its
/// own emissions by a fresh nonce, since a tap also hears the tests running beside it.
@Suite(.scratchDirectory)
struct LogTapTests {
    /// One emission at each level, each with a public, a redacted, a hashed and an `.auto` value, reaches the tap once,
    /// in order, with its level, its category and every value written out, the private ones included.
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
                LogRecord(level: .debug, category: .crypto, text: "debug \(nonce) \(secret) \(hashed) 7", origin: .outsideAnyCrashWorld),
                LogRecord(level: .info, category: .crypto, text: "info \(nonce) \(secret)", origin: .outsideAnyCrashWorld),
                LogRecord(level: .notice, category: .sync, text: "notice \(nonce) \(hashed)", origin: .outsideAnyCrashWorld),
                LogRecord(level: .error, category: .store, text: "error \(nonce) \(secret)", origin: .outsideAnyCrashWorld),
                LogRecord(level: .fault, category: .ownership, text: "fault \(nonce) true", origin: .outsideAnyCrashWorld),
            ])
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
#endif
