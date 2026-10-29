import FabricCore
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import Testing

/// The observation window across engine instances (backbone 2.3, BB CR-W13-4): the final unit stores the response's
/// machine receipt with its `next_batch`, and the next engine instance's response from that token is continuous from
/// it when both receipts are of one boot session, `unobserved` otherwise. A new engine instance stands for the next
/// owner of a handover, a crash or a relaunch.
@Suite(.scratchDirectory)
struct SyncEngineMachineReceiptTests {
    /// The first response a new engine instance receives from a stored token is continuous from the receipt the token's
    /// response stored, spanning exactly the machine time between the two receipts when both are of one boot session:
    /// 7 s of the manual clock pass between the two instances.
    @Test func nextInstanceContinuesTheWindowFromTheStoredReceipt() async throws {
        // Arrange
        let local = try await LocalEngine.make()
        let machine = MachineReceiptScript.machine(of: local, boot: MachineReceiptScript.boot)
        local.server.answer(since: nil, with: .body(SyntheticSync.response(nextBatch: "s1")))
        try await local.apply(through: "s1", machine: machine)
        let stored = try await local.read { snapshot throws(StoreFailure) in try MachineReceiptScript.receipt(snapshot) }
        await local.time.advance(by: .seconds(7))
        local.server.answer(since: "s1", with: .body(SyntheticSync.response(nextBatch: "s2")))
        let subscription = local.feed.subscribeToEveryCommit()

        // Act
        try await local.apply(through: "s2", machine: machine)
        let windows = MachineReceiptScript.windows(subscription.drain())

        // Assert
        #expect(stored == .machine(MachineReceipt(bootSession: MachineReceiptScript.boot, nanoseconds: MachineReceiptScript.bootNanoseconds)))
        #expect(windows == [.continuous(span: .seconds(7))])
    }

    /// A receipt of another boot session, or one ahead of the new receipt (a clock that restarted), proves nothing:
    /// the next instance's first window is `unobserved`, and so is it without any stored receipt; the instance's own
    /// second response is continuous from its first, over the 3 s the manual clock moved between them.
    @Test(arguments: StaleReceipt.allCases)
    func receiptOfAnotherBootOrAheadLeavesTheWindowUnobserved(stale: StaleReceipt) async throws {
        // Arrange
        let local = try await LocalEngine.make()
        local.server.answer(since: nil, with: .body(SyntheticSync.response(nextBatch: "s1")))
        try await local.apply(through: "s1", machine: stale.first(of: local))
        local.server.answer(since: "s1", with: .body(SyntheticSync.response(nextBatch: "s2")))
        let subscription = local.feed.subscribeToEveryCommit()

        // Act
        let run = local.start(machine: stale.next(of: local))
        await local.server.parked(since: "s2")
        await local.time.advance(by: .seconds(3))
        local.server.answer(since: "s2", with: .body(SyntheticSync.response(nextBatch: "s3")))
        try await run.stop(whenParkedFrom: "s3")
        let windows = MachineReceiptScript.windows(subscription.drain())

        // Assert
        #expect(windows == [.unobserved, .continuous(span: .seconds(3))])
    }

    /// A continuity loss drops the receipt with the token (DC 6.8): the skeleton that follows starts no window from
    /// a receipt of the old stream.
    @Test func continuityLossDropsTheStoredReceipt() async throws {
        // Arrange
        let local = try await LocalEngine.make()
        let machine = MachineReceiptScript.machine(of: local, boot: MachineReceiptScript.boot)
        local.server.answer(since: nil, with: .body(SyntheticSync.response(nextBatch: "s1")))
        try await local.apply(through: "s1", machine: machine)
        let before = try await local.read { snapshot throws(StoreFailure) in try MachineReceiptScript.receipt(snapshot) }

        // Act
        _ = try await SchemaFixture.write(local.writer) { txn throws(StoreFailure) in
            try StreamPositionStore.resetStream(in: &txn)
        }
        let receipt = try await local.read { snapshot throws(StoreFailure) in try MachineReceiptScript.receipt(snapshot) }

        // Assert
        #expect(before == .machine(MachineReceipt(bootSession: MachineReceiptScript.boot, nanoseconds: MachineReceiptScript.bootNanoseconds)))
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
    func first(of local: LocalEngine) -> MachineClock {
        switch self {
        case .anotherBoot: MachineReceiptScript.machine(of: local, boot: Array(repeating: 9, count: 16))
        case .ahead: MachineReceiptScript.machine(of: local, boot: MachineReceiptScript.boot, shift: .seconds(3_600))
        case .unstamped: .unavailable
        }
    }

    /// The clock of the next instance.
    func next(of local: LocalEngine) -> MachineClock {
        MachineReceiptScript.machine(of: local, boot: MachineReceiptScript.boot)
    }
}

/// Clocks and readings of the machine receipt tests.
enum MachineReceiptScript {
    /// The boot session of the scripted machine.
    static let boot: [UInt8] = Array(repeating: 1, count: 16)
    /// The scripted machine's reading at the local engine's manual clock's start: an hour after boot.
    static let bootNanoseconds: Int64 = 3_600_000_000_000

    /// The machine clock of `boot` over `local`'s manual clock, reading its start as `bootNanoseconds` plus `shift`.
    static func machine(of local: LocalEngine, boot: [UInt8], shift: Duration = .zero) -> MachineClock {
        let shifted = shift.components.seconds * 1_000_000_000 + shift.components.attoseconds / 1_000_000_000
        let epoch = MachineEpoch(nanosecondsSinceBoot: bootNanoseconds + shifted, origin: local.time.continuous.continuousInstant)
        return .manual(epoch: epoch, bootSession: boot)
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
