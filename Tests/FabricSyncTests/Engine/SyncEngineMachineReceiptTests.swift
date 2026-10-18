import FabricCore
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Foundation
import Testing

/// The observation window across engine instances (backbone 2.3, BB CR-W13-4): the final unit stores the response's
/// machine receipt with its `next_batch`, and the next engine instance's response from that token is continuous from
/// it when both receipts are of one boot session, `unobserved` otherwise. A new engine instance stands for the next
/// owner of a handover, a crash or a relaunch.
@Suite(.scratchDirectory)
struct SyncEngineMachineReceiptTests {
    /// The first response a new engine instance receives from a stored token is continuous from the receipt the token's
    /// response stored, at most the time that passed between the two receipts, when both are of one boot session.
    @Test func nextInstanceContinuesTheWindowFromTheStoredReceipt() async throws {
        // Arrange
        let local = try await LocalEngine.make()
        let machine = MachineReceiptScript.machine(boot: MachineReceiptScript.boot)
        local.server.answer(since: nil, with: .body(SyntheticSync.response(nextBatch: "s1")))
        let firstStarted = ContinuousClock.now
        try await local.sync(machine: machine) { snapshot throws(StoreFailure) in try CatchUpScript.position(snapshot) == "s1" }
        let firstEnded = ContinuousClock.now
        let stored = try await local.read { snapshot throws(StoreFailure) in try MachineReceiptScript.receipt(snapshot) }
        local.server.answer(since: "s1", with: .body(SyntheticSync.response(nextBatch: "s2")))
        local.server.answer(since: "s2", with: .body(SyntheticSync.response(nextBatch: "s2")))
        let subscription = local.feed.subscribeToEveryCommit()
        let secondStarted = ContinuousClock.now

        // Act
        try await local.sync(machine: machine) { snapshot throws(StoreFailure) in try CatchUpScript.position(snapshot) == "s2" }
        let secondEnded = ContinuousClock.now
        let windows = MachineReceiptScript.windows(subscription.drain())

        // Assert
        guard case .machine = stored else {
            Issue.record("the skeleton's position holds no receipt")
            return
        }
        guard case .continuous(let span) = windows.first else {
            Issue.record("the next instance's first window is not continuous: \(windows)")
            return
        }
        #expect(span >= firstEnded.duration(to: secondStarted), "span \(span)")
        #expect(span <= firstStarted.duration(to: secondEnded), "span \(span)")
    }

    /// A receipt of another boot session, or one ahead of the new receipt (a clock that restarted), proves nothing:
    /// the next instance's first window is `unobserved`, and so is it without any stored receipt.
    @Test(arguments: StaleReceipt.allCases)
    func receiptOfAnotherBootOrAheadLeavesTheWindowUnobserved(stale: StaleReceipt) async throws {
        // Arrange
        let local = try await LocalEngine.make()
        local.server.answer(since: nil, with: .body(SyntheticSync.response(nextBatch: "s1")))
        try await local.sync(machine: stale.first) { snapshot throws(StoreFailure) in try CatchUpScript.position(snapshot) == "s1" }
        local.server.answer(since: "s1", with: .body(SyntheticSync.response(nextBatch: "s2")))
        local.server.answer(since: "s2", with: .body(SyntheticSync.response(nextBatch: "s3")))
        local.server.answer(since: "s3", with: .body(SyntheticSync.response(nextBatch: "s3")))
        let subscription = local.feed.subscribeToEveryCommit()

        // Act
        try await local.sync(machine: stale.next) { snapshot throws(StoreFailure) in try CatchUpScript.position(snapshot) == "s3" }
        let windows = MachineReceiptScript.windows(subscription.drain())

        // Assert
        #expect(windows.first == .unobserved)
        guard windows.count >= 2, case .continuous = windows[1] else {
            Issue.record("the instance's own second window is not continuous: \(windows)")
            return
        }
    }

    /// A continuity loss drops the receipt with the token (DC 6.8): the skeleton that follows starts no window from
    /// a receipt of the old stream.
    @Test func continuityLossDropsTheStoredReceipt() async throws {
        // Arrange
        let local = try await LocalEngine.make()
        let machine = MachineReceiptScript.machine(boot: MachineReceiptScript.boot)
        local.server.answer(since: nil, with: .body(SyntheticSync.response(nextBatch: "s1")))
        try await local.sync(machine: machine) { snapshot throws(StoreFailure) in try CatchUpScript.position(snapshot) == "s1" }

        // Act
        _ = try await SchemaFixture.write(local.writer) { txn throws(StoreFailure) in
            try StreamPositionStore.resetStream(in: &txn)
        }
        let receipt = try await local.read { snapshot throws(StoreFailure) in try MachineReceiptScript.receipt(snapshot) }

        // Assert
        #expect(receipt == .unstamped)
    }
}

/// The receipts of `receiptOfAnotherBootOrAheadLeavesTheWindowUnobserved`.
enum StaleReceipt: String, Sendable, CaseIterable, CustomTestStringConvertible {
    /// The stored receipt is of another boot session.
    case anotherBoot
    /// The stored receipt lies an hour ahead of the next one.
    case ahead
    /// The token's response stored no receipt.
    case unstamped

    /// The name in test results.
    var testDescription: String {
        rawValue
    }

    /// The clock of the instance that stores the token.
    var first: MachineClock {
        switch self {
        case .anotherBoot: MachineReceiptScript.machine(boot: Array(repeating: 9, count: 16))
        case .ahead: MachineReceiptScript.machine(boot: MachineReceiptScript.boot, shift: .seconds(3_600))
        case .unstamped: .unavailable
        }
    }

    /// The clock of the next instance.
    var next: MachineClock {
        MachineReceiptScript.machine(boot: MachineReceiptScript.boot)
    }
}

/// Clocks and readings of the machine receipt tests.
enum MachineReceiptScript {
    /// The boot session of the scripted machine.
    static let boot: [UInt8] = Array(repeating: 1, count: 16)
    /// The instant the scripted machine booted.
    static let origin = ContinuousClock.now

    /// A machine clock of `boot` that reads an instant as its distance from `origin`, `shift` ahead.
    static func machine(boot: [UInt8], shift: Duration = .zero) -> MachineClock {
        MachineClock { instant in
            let since = (origin.duration(to: instant) + shift).components
            return .machine(MachineReceipt(bootSession: boot, nanoseconds: since.seconds * 1_000_000_000 + since.attoseconds / 1_000_000_000))
        }
    }

    /// The stored position's receipt.
    static func receipt(_ snapshot: borrowing ReadTransaction) throws(StoreFailure) -> ReceiptStamp {
        guard case .stored(let record) = try snapshot.streamPosition() else {
            return .unstamped
        }
        return record.receipt
    }

    /// The windows of the incremental batches among `records`, in commit order.
    static func windows(_ records: [CommitRecord]) -> [ObservationWindow] {
        records.compactMap { record -> ObservationWindow? in
            guard case .syncBatch(_, .incremental(let window), _, _) = record.origin else {
                return nil
            }
            return window
        }
    }
}
