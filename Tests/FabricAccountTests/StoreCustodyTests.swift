import FabricAPI
import FabricAccount
import FabricCore
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestTime
import Foundation
import Synchronization
import Testing

/// The custody check (EI 1.7): Keychain first, store second, the watermark comparison with its one repeat, and
/// the rule that unavailability and absence never write or delete anything (C6, C13, C29, C56, C99).
@Suite(.serialized, .scratchDirectory)
struct StoreCustodyTests {
    /// For every class of unavailable keychain, and for a dialog nobody answers, another process's launch check
    /// reports `waitingForKey` with that reason, the account's key slot and its credential read report the same
    /// unavailability instead of "no session", and nothing is written or deleted: no Keychain write, the item's bytes,
    /// the store's bytes and the registry row stay as they were (C6, C56, C99). A status answers by itself before the
    /// Keychain clock moves (the check has returned once the custodian is idle); an unanswered dialog answers exactly at
    /// the 50 ms launch deadline, not a nanosecond before.
    @Test(arguments: KeychainFault.all)
    func anUnavailableSecretStoreWritesAndDeletesNothingAndEveryReadReportsItsReason(_ fault: KeychainFault) async throws {
        // Arrange
        let fixture = try await CustodyFixture.make()
        guard case .usable = await fixture.custody.check(fixture.account, deadline: .launch) else {
            Issue.record("the fixture store is not usable")
            return
        }
        let writer = try await fixture.writer()
        try await CustodyFixture.storeCredentials(writer, token: "syt_alice_token", generation: 2)
        await writer.release()
        let registry = try await fixture.activeRegistry(as: .agent)
        let rowBefore = try await fixture.registryRow(registry)
        let digestBefore = try fixture.storeDigest()
        let itemBefore = fixture.keychain.value(of: fixture.item)
        let writesBefore = fixture.keychain.counts.writes
        let readsBefore = fixture.keychain.counts.reads
        let release = DispatchSemaphore(value: 0)
        fault.apply(to: fixture.keychain, release: release)
        let process = fixture.anotherProcess()
        let credentials = CredentialStore(registry: registry)
        let clock = fixture.keychainClock
        let returned = ReturnFlag()
        let checking = clock.activity.root("test.custody.check") {
            let verdict = await process.custody.check(fixture.account, deadline: .launch)
            returned.mark()
            return verdict
        }
        await fault.waitUntilTheCheckGotAsFarAsItCan(on: clock, keychain: fixture.keychain, readsBefore: readsBefore)

        // Act
        let answeredAtOnce = returned.isMarked
        await clock.advance(by: .milliseconds(50) - .nanoseconds(1))
        let answeredBeforeTheDeadline = returned.isMarked
        await clock.advance(by: .nanoseconds(1))
        let verdict = await checking.value
        let slot = process.custodian.sealingKey(for: fixture.account).currentSealingKey()
        await credentials.attach(
            fixture.account,
            readers: try ReaderPool(
                store: fixture.store, connections: ReaderCount(1), profile: .host,
                sealing: process.custodian.sealingKey(for: fixture.account)),
            route: .nonOwner(NoRefreshRequests()))
        let read = await credentials.current(for: fixture.account)
        let rowAfter = try await fixture.registryRow(registry)
        release.signal()

        // Assert
        #expect(answeredAtOnce == fault.answersAtOnce)
        #expect(answeredBeforeTheDeadline == fault.answersAtOnce)
        #expect(verdict == .waitingForKey(fault.reason))
        guard case .unavailable(let slotReason) = slot, case .unavailable(let readReason) = read else {
            Issue.record("expected unavailable, got slot \(slot) and read \(read)")
            return
        }
        #expect(slotReason == fault.reason)
        #expect(readReason == fault.reason)
        #expect(writesBefore == 0)
        #expect(fixture.keychain.counts.writes == 0)
        #expect(fixture.keychain.value(of: fixture.item) == itemBefore)
        try #expect(fixture.storeDigest() == digestBefore)
        #expect(rowAfter == rowBefore)
    }

    /// A relaunched process whose keychain answers "interaction not allowed" for 30 seconds of wake and unlock
    /// retries (one every 5 s, no timer loop) waits with the store untouched, and the first retry after the
    /// keychain opens finds the store usable and reads the token sealed before the outage (C29).
    @Test func keychainUnavailable30sThenOpens() async throws {
        // Arrange
        let fixture = try await CustodyFixture.make()
        _ = await fixture.custody.check(fixture.account, deadline: .launch)
        let writer = try await fixture.writer()
        try await CustodyFixture.storeCredentials(writer, token: "syt_alice_token", generation: 3)
        await writer.release()
        let registry = try await fixture.activeRegistry(as: .agent)
        let digestBefore = try fixture.storeDigest()
        let process = fixture.anotherProcess()
        let credentials = CredentialStore(registry: registry)
        await credentials.attach(
            fixture.account,
            readers: try ReaderPool(
                store: fixture.store, connections: ReaderCount(1), profile: .host,
                sealing: process.custodian.sealingKey(for: fixture.account)),
            route: .nonOwner(NoRefreshRequests()))
        fixture.keychain.failEveryCall(with: .interactionNotAllowed)

        // Act
        var outage: [CustodyVerdict] = []
        for _ in stride(from: 0, to: 30, by: 5) {
            outage.append(await process.custody.check(fixture.account, deadline: .background))
        }
        let readDuringOutage = await credentials.current(for: fixture.account)
        let digestDuringOutage = try fixture.storeDigest()
        fixture.keychain.answerNormally()
        let opened = await process.custody.check(fixture.account, deadline: .background)
        let readAfter = await credentials.current(for: fixture.account)

        // Assert
        #expect(outage == Array(repeating: .waitingForKey(.interactionRequired), count: 6))
        guard case .unavailable(.interactionRequired) = readDuringOutage else {
            Issue.record("expected the credential read to wait, got \(readDuringOutage)")
            return
        }
        #expect(digestDuringOutage == digestBefore)
        guard case .usable(let identity) = opened else {
            Issue.record("expected usable after the keychain opened, got \(opened)")
            return
        }
        #expect(identity.storeID == fixture.storeID)
        guard case .token(let token, let generation, _) = readAfter else {
            Issue.record("expected the stored token, got \(readAfter)")
            return
        }
        #expect(token.revealForAuthorizationHeader() == "syt_alice_token")
        try #expect(generation == CredentialGeneration(3))
        #expect(fixture.keychain.counts.writes == 0)
    }

    /// A store whose item the keychain reports as not found is `keyMissing(.itemAbsent)`: the store's bytes, its
    /// directory listing and the registry row are unchanged and no item is created (C29: never "start fresh").
    @Test func itemNotFoundWithStoreKeepsStoreUntouched() async throws {
        // Arrange
        let fixture = try await CustodyFixture.make()
        let registry = try await fixture.activeRegistry(as: .agent)
        let rowBefore = try await fixture.registryRow(registry)
        let digestBefore = try fixture.storeDigest()
        let listingBefore = try FileManager.default.contentsOfDirectory(atPath: fixture.store.paths.directory.path()).sorted()
        fixture.keychain.removeBehindTheBack(fixture.item)

        // Act
        let verdict = await fixture.custody.check(fixture.account, deadline: .background)
        let again = await fixture.custody.check(fixture.account, deadline: .background)

        // Assert
        #expect(verdict == .keyMissing(.itemAbsent))
        #expect(again == .keyMissing(.itemAbsent))
        try #expect(fixture.storeDigest() == digestBefore)
        try #expect(FileManager.default.contentsOfDirectory(atPath: fixture.store.paths.directory.path()).sorted() == listingBefore)
        try await #expect(fixture.registryRow(registry) == rowBefore)
        #expect(fixture.keychain.value(of: fixture.item) == nil)
        #expect(fixture.keychain.counts.writes == 0)
    }

    /// An owner that commits a watermark and then mirrors it, interleaved with another process's checks, never
    /// makes a healthy store look rolled back (R1-IC-11). First deterministically: the owner commits and mirrors
    /// one more output inside every Keychain read the checker makes, which a check that read the store first
    /// would see as `keychainAhead` twice. Then with real concurrency: an owner with a `CustodyMirror` publishing
    /// 40 outputs while another process checks the store over and over.
    @Test func concurrentWatermarkMirrorNeverRetiresHealthyStore() async throws {
        // Arrange
        let fixture = try await CustodyFixture.make()
        guard case .usable(let identity) = await fixture.custody.check(fixture.account, deadline: .launch) else {
            Issue.record("the fixture store is not usable")
            return
        }
        let writer = try await fixture.writer()
        let checker = fixture.anotherProcess()
        let interleaving = OwnerInterleaving(writer: writer, keychain: fixture.keychain, item: fixture.item, fixture: fixture)
        let mirror = CustodyMirror(
            lease: writer, identity: identity, watermarks: StoreWatermarkSource(readers: try fixture.readers()),
            maintainer: fixture.custodian.maintainer)

        // Act
        fixture.keychain.onEveryRead { interleaving.commitAndMirrorOne() }
        var interleaved: [CustodyVerdict] = []
        for _ in 0..<5 {
            interleaved.append(await checker.custody.check(fixture.account, deadline: .background))
        }
        fixture.keychain.onEveryRead {}
        let concurrent = await withTaskGroup(of: [CustodyVerdict].self) { group in
            group.addTask {
                for _ in 0..<40 {
                    guard let committed = try? await CustodyFixture.advanceWatermark(writer) else {
                        return []
                    }
                    _ = await mirror.ensure(atLeast: CustodyWatermark(committed))
                }
                return []
            }
            group.addTask {
                var verdicts: [CustodyVerdict] = []
                for _ in 0..<40 {
                    verdicts.append(await checker.custody.check(fixture.account, deadline: .background))
                }
                return verdicts
            }
            return await group.reduce(into: [CustodyVerdict]()) { $0 += $1 }
        }
        await mirror.finish()
        await writer.release()

        // Assert
        #expect(interleaved.count == 5)
        #expect(interleaved.filter { !$0.isUsable }.isEmpty, "\(interleaved)")
        #expect(interleaving.outputs == 5)
        #expect(concurrent.count == 40)
        #expect(concurrent.filter { !$0.isUsable }.isEmpty, "\(concurrent.filter { !$0.isUsable })")
        #expect(fixture.keychainWatermark == 45)
    }

    /// The one repeat of R1-IC-11: a comparison that finds the Keychain ahead once and level on the repeat is
    /// usable; ahead on both reads it is `rolledBack(.keychainAhead)`, and the store is left as it was.
    @Test func keychainAheadIsActedOnOnlyWhenTheRepeatAgrees() async throws {
        // Arrange
        let fixture = try await CustodyFixture.make()
        let onceStale = ScriptedBindings(staleReads: 1)
        let alwaysStale = ScriptedBindings(staleReads: 2)
        fixture.keychain.overwrite(fixture.item, with: fixture.itemBytes(watermark: 1))
        let writer = try await fixture.writer()
        try await CustodyFixture.advanceWatermark(writer)
        await writer.release()
        let digestBefore = try fixture.storeDigest()

        // Act
        let recovered = await StoreCustody(
            custodian: fixture.custodian, host: fixture.host, bindings: onceStale, root: fixture.paths
        ).check(fixture.account, deadline: .launch)
        let rolledBack = await StoreCustody(
            custodian: fixture.custodian, host: fixture.host, bindings: alwaysStale, root: fixture.paths
        ).check(fixture.account, deadline: .launch)

        // Assert
        #expect(recovered.isUsable, "\(recovered)")
        #expect(rolledBack == .retired(.rolledBack(.keychainAhead)))
        #expect(onceStale.reads == 2)
        #expect(alwaysStale.reads == 2)
        try #expect(fixture.storeDigest() == digestBefore)
    }

    /// A copy of the store directory restored on the same Mac with no outbound output after the copy was taken
    /// stays usable: it can reuse nothing (EI 1.7). The same copy restored after one more output left the
    /// process is behind the Keychain mirror and is retired as rolled back.
    @Test func directoryRestoreWithoutLaterOutboundUseStaysUsable() async throws {
        // Arrange
        let fixture = try await CustodyFixture.make()
        guard case .usable(let identity) = await fixture.custody.check(fixture.account, deadline: .launch) else {
            Issue.record("the fixture store is not usable")
            return
        }
        let writer = try await fixture.writer()
        let mirror = CustodyMirror(
            lease: writer, identity: identity, watermarks: StoreWatermarkSource(readers: try fixture.readers()),
            maintainer: fixture.custodian.maintainer)
        for _ in 0..<3 {
            _ = await mirror.ensure(atLeast: CustodyWatermark(try await CustodyFixture.advanceWatermark(writer)))
        }
        await mirror.finish()
        await writer.release()
        let backup = try DirectoryCopy.take(fixture.store.paths.directory)

        // Act
        try DirectoryCopy.restore(backup, to: fixture.store.paths.directory)
        let restoredQuietly = await fixture.anotherProcess().custody.check(fixture.account, deadline: .launch)
        let laterWriter = try await fixture.writer()
        guard case .usable(let later) = restoredQuietly else {
            Issue.record("expected the quiet restore to be usable, got \(restoredQuietly)")
            return
        }
        let laterMirror = CustodyMirror(
            lease: laterWriter, identity: later, watermarks: StoreWatermarkSource(readers: try fixture.readers()),
            maintainer: fixture.custodian.maintainer)
        let fourth = await laterMirror.ensure(atLeast: CustodyWatermark(try await CustodyFixture.advanceWatermark(laterWriter)))
        await laterMirror.finish()
        await laterWriter.release()
        try DirectoryCopy.restore(backup, to: fixture.store.paths.directory)
        let restoredAfterOutput = await fixture.anotherProcess().custody.check(fixture.account, deadline: .launch)

        // Assert
        #expect(later.storeWatermark == CustodyWatermark(3))
        #expect(later.keychainWatermark == CustodyWatermark(3))
        #expect(fourth == .mirrored(CustodyWatermark(4)))
        #expect(restoredAfterOutput == .retired(.rolledBack(.keychainAhead)))
    }

    /// A store whose binding names another Mac (Migration Assistant, a clone) is retired before any use, with
    /// the key still published so its history stays readable; a missing store directory is `storeMissing`.
    @Test func copiedOrMissingStoreIsRetired() async throws {
        // Arrange
        let fixture = try await CustodyFixture.make()
        let missing = try await CustodyFixture.make()
        fixture.host.becomeAnotherMac()
        try FileManager.default.removeItem(at: missing.store.paths.directory)

        // Act
        let copied = await fixture.custody.check(fixture.account, deadline: .launch)
        let gone = await missing.custody.check(missing.account, deadline: .launch)

        // Assert
        #expect(copied == .retired(.copiedFromAnotherMac))
        #expect(!fixture.custodian.sealingKey(for: fixture.account).isUnavailable)
        #expect(gone == .retired(.storeMissing))
        #expect(missing.keychain.counts.reads == 0)
    }
}

/// One way the keychain can fail to answer (EI 1.6 OSStatus table, K2).
enum KeychainFault: Sendable, CustomTestStringConvertible {
    /// Every call answers this status, which the table classifies as this reason.
    case status(KeychainStatus, Unavailability)
    /// Reads block on a dialog nobody answers.
    case dialogNeverAnswered

    /// Every case the test covers.
    static let all: [KeychainFault] = [
        .status(.interactionNotAllowed, .interactionRequired),
        .status(.authFailed, .denied),
        .status(.userCanceled, .denied),
        .status(.noSuchKeychain, .transient(code: -25294)),
        .status(.noDefaultKeychain, .transient(code: -25307)),
        .status(.notAvailable, .transient(code: -25291)),
        .status(KeychainStatus(-25244), .transient(code: -25244)),
        .dialogNeverAnswered,
    ]

    /// Whether the keychain answers the check by itself (a status), rather than the launch deadline answering for a
    /// dialog nobody answers.
    var answersAtOnce: Bool {
        switch self {
        case .status: true
        case .dialogNeverAnswered: false
        }
    }

    /// Returns once a check started on `clock` got as far as this fault lets it go without the clock moving: for a
    /// status, until the custodian is idle (no task busy and no Keychain call outstanding), so the check has its answer;
    /// for a dialog, until the read reached the keychain and the check's deadline is parked on the clock.
    func waitUntilTheCheckGotAsFarAsItCan(on clock: ManualTimeSource, keychain: KeychainDouble, readsBefore: Int) async {
        switch self {
        case .status:
            _ = await clock.activity.idle()
        case .dialogNeverAnswered:
            await keychain.waitForReads(atLeast: readsBefore + 1)
            await clock.continuous.sleepers(atLeast: 1)
        }
    }

    /// The reason the check must report.
    var reason: Unavailability {
        switch self {
        case .status(_, let reason): reason
        case .dialogNeverAnswered: .interactionRequired
        }
    }

    /// Configures the double.
    func apply(to keychain: KeychainDouble, release: DispatchSemaphore) {
        switch self {
        case .status(let status, _): keychain.failEveryCall(with: status)
        case .dialogNeverAnswered: keychain.blockReads(until: release)
        }
    }

    /// The case in test output.
    var testDescription: String {
        switch self {
        case .status(let status, _): "status \(status)"
        case .dialogNeverAnswered: "dialog never answered"
        }
    }
}

/// A requester that drops every refresh request.
struct NoRefreshRequests: RefreshRequesting {
    /// Drops it.
    func requestRefresh(for account: AccountKey) async {}
}

/// The owner of another process, committing and mirroring one output synchronously inside a Keychain read of
/// the checker (the read blocks its lane thread until the output is committed and mirrored).
final class OwnerInterleaving: Sendable {
    /// The owner's writer.
    private let writer: FencedWriter
    /// The keychain the owner's mirror writes.
    private let keychain: KeychainDouble
    /// The item.
    private let item: KeychainItemName
    /// The fixture, for the item layout.
    private let fixture: CustodyFixture
    /// The outputs published so far.
    private let count = Mutex(0)

    /// An owner over `writer`.
    init(writer: FencedWriter, keychain: KeychainDouble, item: KeychainItemName, fixture: CustodyFixture) {
        self.writer = writer
        self.keychain = keychain
        self.item = item
        self.fixture = fixture
    }

    /// The outputs published.
    var outputs: Int { count.withLock { $0 } }

    /// Commits one watermark advance, then writes it into the item, before returning.
    func commitAndMirrorOne() {
        let done = DispatchSemaphore(value: 0)
        let committed = Mutex<UInt64?>(nil)
        Task { [writer] in
            let value = try? await CustodyFixture.advanceWatermark(writer)
            committed.withLock { $0 = value }
            done.signal()
        }
        done.wait()
        guard let watermark = committed.withLock({ $0 }) else {
            return
        }
        keychain.overwrite(item, with: fixture.itemBytes(watermark: watermark))
        count.withLock { $0 += 1 }
    }
}

/// A binding source whose first reads report the store one watermark behind what it holds, as a stale view
/// would, then the truth.
final class ScriptedBindings: BindingSource {
    /// The real reader.
    private let inner = StoreBindingReader(profile: .host)
    /// Reads still to report stale, and the reads made.
    private let state: Mutex<ScriptState>

    /// A source whose first `staleReads` reads are one behind.
    init(staleReads: Int) {
        state = Mutex(ScriptState(staleLeft: staleReads, reads: 0))
    }

    /// The reads made.
    var reads: Int { state.withLock { $0.reads } }

    /// The binding, one watermark behind while stale reads remain.
    func binding(of store: StoreLocation) async -> BindingRead {
        let stale = state.withLock { state -> Bool in
            state.reads += 1
            defer { state.staleLeft -= 1 }
            return state.staleLeft > 0
        }
        let read = await inner.binding(of: store)
        guard stale, case .bound(let binding) = read, binding.watermark.value > 0 else {
            return read
        }
        return .bound(
            CustodyBinding(
                storeID: binding.storeID, hostUUID: binding.hostUUID, keyCheck: binding.keyCheck,
                watermark: CustodyWatermark(binding.watermark.value - 1)))
    }
}

/// The script of `ScriptedBindings`.
struct ScriptState {
    /// Stale reads left.
    var staleLeft: Int
    /// Reads made.
    var reads: Int
}

/// Copies of an account directory, as a backup tool, Finder or a sync folder would make and restore them.
enum DirectoryCopy {
    /// Copies `directory` aside and returns the copy.
    static func take(_ directory: URL) throws -> URL {
        let copy = try TestScratch.newFolder(named: "account").appending(path: "backup", directoryHint: .isDirectory)
        try FileManager.default.copyItem(at: directory, to: copy)
        return copy
    }

    /// Replaces `directory` with a copy of `backup`.
    static func restore(_ backup: URL, to directory: URL) throws {
        try FileManager.default.removeItem(at: directory)
        try FileManager.default.copyItem(at: backup, to: directory)
    }
}

extension CustodyVerdict {
    /// Whether the verdict is `usable`.
    var isUsable: Bool {
        switch self {
        case .usable: true
        case .waitingForKey, .keyMissing, .retired, .undecided: false
        }
    }
}
