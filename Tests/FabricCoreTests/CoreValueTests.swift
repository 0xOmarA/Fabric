import FabricCore
import Foundation
import Testing

/// Time values, counters, paths, crash points and uncertainty (backbone 2.1, 3.1, 3.7, 5.5).
struct CoreValueTests {
    /// `unsigned.age` is skewed by the sending server's clock (F21), so it is clamped at zero and at a
    /// continuous window's span, and an absent age is unknown rather than zero (backbone 3.7, PN 1.3.4).
    @Test func eventAgeIsClampedBelowAtZeroAndAboveAtAContinuousWindow() {
        // Arrange
        let window = ObservationWindow.continuous(span: .seconds(30))

        // Act
        let ages = [
            EventAge.atReceipt(reportedMilliseconds: -5_000, window: .unobserved),
            EventAge.atReceipt(reportedMilliseconds: 90_000, window: window),
            EventAge.atReceipt(reportedMilliseconds: 90_000, window: .unobserved),
            EventAge.atReceipt(reportedMilliseconds: nil, window: window),
        ]

        // Assert
        #expect(ages.map { $0.map(\.duration) } == [.known(.zero), .known(.seconds(30)), .known(.seconds(90)), .unknown(.notReportedByServer)])
    }

    /// Persisted deadlines are homeserver milliseconds (backbone 3.7); advancing saturates at both ends of
    /// the `Int64` range, including durations whose milliseconds or seconds do not fit in an `Int64`, instead
    /// of trapping.
    @Test func serverInstantsAdvanceAndMeasureOnTheHomeserverClock() {
        // Arrange
        let start = ServerInstant(milliseconds: 1_700_000_000_000)

        // Act
        let later = start.advanced(by: .seconds(600))
        let saturated = ServerInstant(milliseconds: .max - 1).advanced(by: .seconds(1))
        let farFuture = start.advanced(by: .seconds(Int64.max))
        let farPast = start.advanced(by: .seconds(Int64.min))
        let beyondInt64Seconds = start.advanced(by: .seconds(Int64.max) * 4)

        // Assert
        #expect(later.milliseconds == 1_700_000_600_000)
        #expect(start.duration(to: later) == .seconds(600))
        #expect(start < later)
        #expect(saturated.milliseconds == .max)
        #expect(farFuture.milliseconds == .max)
        #expect(farPast.milliseconds == .min)
        #expect(beyondInt64Seconds.milliseconds == .max)
    }

    /// Commit sequences and generations are validated counters (backbone 3.1): a negative value is a typed
    /// error, and `next` advances by exactly one.
    @Test func countersRefuseNegativeValuesAndAdvanceByOne() throws {
        // Arrange
        let sequence = try CommitSeq(41)

        // Act
        let next = try sequence.next()
        let negative = Result { try OwnershipGeneration(-1) }

        // Assert
        #expect(next.value == 42)
        #expect(next > sequence)
        #expect(throws: CounterError.negative(-1)) { try negative.get() }
        #expect(TraceID.random().description.count == 32)
    }

    /// A build number starts at one (backbone 3.8), so zero and negative values are both refused as not
    /// positive rather than zero being reported as negative.
    @Test func buildNumbersRefuseZeroAndNegativeValuesAsNotPositive() throws {
        // Arrange
        let candidates: [Int64] = [0, -1, 1]

        // Act
        let results = candidates.map { candidate in Result { () throws(CounterError) in try BuildNumber(candidate) } }

        // Assert
        #expect(throws: CounterError.notPositive(0)) { try results[0].get() }
        #expect(throws: CounterError.notPositive(-1)) { try results[1].get() }
        #expect(try results[2].get().value == 1)
    }

    /// Every file other packages open comes from `FabricPaths`, so the layout of backbone 2.1 is checked once
    /// here for an arbitrary root, along with the per-channel names, written out on purpose: they are the identities
    /// this test pins.
    @Test func pathsFollowTheBackboneLayoutUnderAnyRoot() throws {
        // Arrange
        let root = URL(filePath: "/fabric-root", directoryHint: .isDirectory)
        let key = try AccountKey("0123456789abcdef0123456789abcdef")

        // Act
        let paths = FabricPaths(root: root)
        let account = paths.account(key)

        // Assert
        #expect(account.store.path(percentEncoded: false) == "/fabric-root/accounts/0123456789abcdef0123456789abcdef/store.sqlite")
        #expect(account.ownerLock.lastPathComponent == "owner.lock")
        #expect(account.spillFile(.sync).path(percentEncoded: false).hasSuffix("/staging/spill/sync.json"))
        #expect(account.partialSpillFile(.intent(idBytes: [0xAB, 0x01])).lastPathComponent == "intent-ab01.json.partial")
        #expect(account.mediaCache.path(percentEncoded: false) == "/fabric-root/Caches/0123456789abcdef0123456789abcdef/media/")
        #expect(paths.appLock.lastPathComponent == "app.lock")
        #expect(Channel.allCases.map(\.dataRootName) == ["Fabric", "Fabric Dev", "Fabric Tests"])
        #expect(Channel.allCases.map(\.bundleIdentifier) == ["app.fabric.mac", "app.fabric.mac.dev", "app.fabric.mac.tests"])
        #expect(Channel.development.agentLabel == "app.fabric.mac.dev.agent")
    }

    /// The tests channel shares no name with a real one: its identifier (the bundle identifier, log and signpost
    /// subsystem, sign-in scheme and signal prefix), agent label, Keychain prefix and data root differ from both real
    /// channels', its identifier is not under `app.fabric.test.`, which marks one test run's Keychain namespace, and it
    /// still starts with `app.fabric.mac`, which the sign-in redirect scheme must (E13).
    @Test func theTestsChannelSharesNoNameWithARealOne() {
        // Arrange
        let tests = Channel.tests

        // Act
        let real = Channel.real

        // Assert
        #expect(real == [.release, .development])
        #expect(Channel.allCases.filter { !$0.isReal } == [.tests])
        #expect(real.allSatisfy { $0.bundleIdentifier != tests.bundleIdentifier && $0.dataRootName != tests.dataRootName })
        #expect(real.allSatisfy { $0.agentLabel != tests.agentLabel && $0.keychainServicePrefix != tests.keychainServicePrefix })
        #expect(Channel.allCases.allSatisfy { !$0.bundleIdentifier.hasPrefix("app.fabric.test.") })
        #expect(tests.bundleIdentifier.hasPrefix("app.fabric.mac."))
    }

    /// The standard root of a channel lives under its own Application Support and Caches folders, so the tests
    /// channel never touches a real channel's data.
    @Test func standardPathsUseTheChannelsDataRoot() throws {
        // Arrange
        let channel = Channel.tests

        // Act
        let paths = try FabricPaths.standard(for: channel)

        // Assert
        #expect(paths.root.path(percentEncoded: false).hasSuffix("/Library/Application Support/Fabric Tests/"))
        #expect(paths.cachesRoot.path(percentEncoded: false).hasSuffix("/Library/Caches/Fabric Tests/"))
    }

    // Process-wide arming exists in debug builds only (`CrashPoints`); the report suites' release build compiles this
    // file without the test that arms.
    #if DEBUG
    /// Crash tests depend on rules matching exactly the occurrence they name (BB-A4, PN-S4): an indexed
    /// `fail` rule fires only at that index and an unarmed point proceeds.
    @Test func armedFailRuleMakesOnlyItsOccurrenceFail() throws {
        // Arrange
        let rules = try CrashPoints.parse("test.only(2)=fail, other.point")
        rules.forEach(CrashPoints.arm)
        defer {
            CrashPoints.disarm(name: "test.only")
            CrashPoints.disarm(name: "other.point")
        }

        // Act
        let outcomes = [CrashPoint("test.only", index: 1).reach(), CrashPoint("test.only", index: 2).reach(), CrashPoint("unarmed").reach()]

        // Assert
        #expect(outcomes == [.proceed, .fail, .proceed])
        #expect(rules == [
            CrashPointRule(name: "test.only", index: .exactly(2), action: .fail),
            CrashPointRule(name: "other.point", index: .any, action: .terminate),
        ])
        #expect(throws: CrashPointRuleError.malformed("x(1")) { try CrashPoints.parse("x(1") }
        #expect(CrashPoint("sync.afterSegment", index: 3).text == "sync.afterSegment(3)")
    }
    #endif

    /// A `trap` rule stops the process with a real crash at its point (a test copy's crash file names the frame), so a
    /// run can plant a crash in the app (`scripts/acceptance.sh --plant-crash`); it parses and decides as
    /// a trap, and any other word after `=` stays malformed.
    @Test func aTrapRuleDecidesATrapAtItsPointOnly() throws {
        // Arrange
        let arming = CrashPointArming(environment: "sync.afterParse=trap")

        // Act
        let rules = try CrashPoints.parse("sync.afterParse=trap, store.beforeCommit(2)=trap")

        // Assert
        #expect(rules == [
            CrashPointRule(name: "sync.afterParse", index: .any, action: .trap),
            CrashPointRule(name: "store.beforeCommit", index: .exactly(2), action: .trap),
        ])
        #expect(arming.decision(for: CrashPoint("sync.afterParse")) == .trap)
        #expect(arming.decision(for: CrashPoint("sync.beforeCommit")) == .proceed)
        #expect(throws: CrashPointRuleError.malformed("sync.afterParse=crash")) { try CrashPoints.parse("sync.afterParse=crash") }
    }

    /// A typo in `FABRIC_CRASH_POINTS` must not let a crash test pass without its crash: the malformed value
    /// becomes a refusal at every point, which arming or disarming in process cannot undo, while an absent
    /// value arms nothing.
    @Test func malformedEnvironmentRulesRefuseEveryPointInsteadOfArmingNothing() {
        // Arrange
        let typo = "sync.afterSegment(2=terminate"
        let point = CrashPoint("sync.afterSegment", index: 2)
        let rescue = CrashPointRule(name: "sync.afterSegment", index: .any, action: .fail)

        // Act
        let malformed = CrashPointArming(environment: typo)
        let rearmed = malformed.arming(rescue).disarming(name: "sync.afterSegment")
        let absent = CrashPointArming(environment: nil)
        let wellFormed = CrashPointArming(environment: "sync.afterSegment(2)")

        // Assert
        #expect(malformed == .malformedEnvironment(.malformed(typo)))
        #expect(malformed.decision(for: CrashPoint("unrelated.point")) == .refuseMalformedEnvironment(.malformed(typo)))
        #expect(rearmed.decision(for: point) == .refuseMalformedEnvironment(.malformed(typo)))
        #expect(absent == .rules([]))
        #expect(absent.decision(for: point) == .proceed)
        #expect(wellFormed.decision(for: point) == .terminate)
        #expect(wellFormed.decision(for: CrashPoint("sync.afterSegment", index: 3)) == .proceed)
        #expect(CrashPointArming(environment: "sync.after)Segment").decision(for: point) == .refuseMalformedEnvironment(.malformed("sync.after)Segment")))
    }

    /// `Knowledge` keeps its four answers distinct through `map` (backbone 5.5), so callers can never mistake
    /// "not known yet" for "confirmed absent".
    @Test func knowledgeKeepsUnknownUnavailableAndAbsentApart() {
        // Arrange
        let answers: [Knowledge<Int>] = [.known(3), .confirmedAbsent, .unknown(.partialData), .unavailable(.locked)]

        // Act
        let mapped = answers.map { $0.map { $0 * 2 } }

        // Assert
        #expect(mapped == [.known(6), .confirmedAbsent, .unknown(.partialData), .unavailable(.locked)])
        #expect(Set(mapped).count == 4)
    }

    /// The skeleton digest identifies one catch-up episode across yields, kills and crashes, so its preimage
    /// layout (the tag followed by the big-endian continuity epoch) is fixed byte for byte, and a digest of
    /// the wrong length is refused.
    @Test func skeletonDigestPreimageCarriesTheBigEndianEpoch() throws {
        // Arrange
        let epoch: Int64 = 0x0102_0304_0506_0708

        // Act
        let preimage = SyncPositionDigest.skeletonPreimage(continuityEpoch: epoch)
        let short = Result { try SyncPositionDigest(bytes: [1, 2]) }

        // Assert
        #expect(preimage == Array("skeleton".utf8) + [1, 2, 3, 4, 5, 6, 7, 8])
        #expect(throws: CounterError.wrongLength(2)) { try short.get() }
    }
}
