import FabricCore
import Foundation
import Testing

/// Time values, counters, paths, crash points and uncertainty (backbone 2.1, 3.1, 3.7, 5.5).
struct CoreValueTests {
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

    @Test func serverInstantsAdvanceAndMeasureOnTheHomeserverClock() {
        // Arrange
        let start = ServerInstant(milliseconds: 1_700_000_000_000)

        // Act
        let later = start.advanced(by: .seconds(600))
        let saturated = ServerInstant(milliseconds: .max - 1).advanced(by: .seconds(1))

        // Assert
        #expect(later.milliseconds == 1_700_000_600_000)
        #expect(start.duration(to: later) == .seconds(600))
        #expect(start < later)
        #expect(saturated.milliseconds == .max)
    }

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

    @Test func pathsFollowTheBackboneLayoutUnderAnyRoot() throws {
        // Arrange
        let root = URL(filePath: "/tmp/fabric-root", directoryHint: .isDirectory)
        let key = try AccountKey("0123456789abcdef0123456789abcdef")

        // Act
        let paths = FabricPaths(root: root)
        let account = paths.account(key)

        // Assert
        #expect(account.store.path(percentEncoded: false) == "/tmp/fabric-root/accounts/0123456789abcdef0123456789abcdef/store.sqlite")
        #expect(account.ownerLock.lastPathComponent == "owner.lock")
        #expect(account.spillFile(.sync).path(percentEncoded: false).hasSuffix("/staging/spill/sync.json"))
        #expect(account.partialSpillFile(.intent(idBytes: [0xAB, 0x01])).lastPathComponent == "intent-ab01.json.partial")
        #expect(account.mediaCache.path(percentEncoded: false) == "/tmp/fabric-root/Caches/0123456789abcdef0123456789abcdef/media/")
        #expect(paths.appLock.lastPathComponent == "app.lock")
        #expect(Channel.allCases.map(\.dataRootName) == ["Fabric", "Fabric Dev"])
        #expect(Channel.development.agentLabel == "app.fabric.mac.dev.agent")
    }

    @Test func standardPathsUseTheChannelsDataRoot() throws {
        // Arrange
        let channel = Channel.development

        // Act
        let paths = try FabricPaths.standard(for: channel)

        // Assert
        #expect(paths.root.path(percentEncoded: false).hasSuffix("/Library/Application Support/Fabric Dev/"))
        #expect(paths.cachesRoot.path(percentEncoded: false).hasSuffix("/Library/Caches/Fabric Dev/"))
    }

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

    @Test func knowledgeKeepsUnknownUnavailableAndAbsentApart() {
        // Arrange
        let answers: [Knowledge<Int>] = [.known(3), .confirmedAbsent, .unknown(.partialData), .unavailable(.locked)]

        // Act
        let mapped = answers.map { $0.map { $0 * 2 } }

        // Assert
        #expect(mapped == [.known(6), .confirmedAbsent, .unknown(.partialData), .unavailable(.locked)])
        #expect(Set(mapped).count == 4)
    }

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
