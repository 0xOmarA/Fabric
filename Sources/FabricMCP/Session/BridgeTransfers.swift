package import FabricCore
package import FabricMCPRelay
package import Foundation
internal import Synchronization
internal import os

/// The file transfers of one connection (agent access 3.2 step 6, 7.7): the agent's half of the bridge's `statFile` and
/// `readFile`. A transfer is numbered, its request goes out on the connection's ordered outbound queue, and the
/// bridge's `fileStat`, `fileChunk`, `fileEnd` and `fileRefused` frames that name it are routed back to its caller.
///
/// A transfer ends at its last answer, when its caller stops reading (its stream is released or its task cancelled),
/// or when the connection closes, which answers every open transfer `gone` and every later one at once, with nothing
/// sent. Nothing outlives its transfer: `openCount` is 0 once every caller has its answer.
///
/// ```swift
/// switch await transfers.stat(path) {
/// case .found(let stat): read(path, expected: stat)
/// case .refused(let reason): refuse(reason)
/// case .gone: clientWentAway()
/// }
/// ```
package final class ConnectionTransfers: Sendable {
    /// The open transfers, the last number given and whether the connection closed.
    private let table = Mutex(TransferTable())
    /// Queues one frame on the connection's outbound queue.
    private let send: @Sendable (AgentFrame) -> Void

    /// The transfers of a connection whose frames `send` queues.
    package init(send: @escaping @Sendable (AgentFrame) -> Void) {
        self.send = send
    }

    /// What the bridge finds at `path`, reading nothing: its stat, its refusal, or `gone` when the connection closed
    /// first.
    package func stat(_ path: String) async -> TransferStat {
        let answers = TrackedStream<TransferStat>.makeStream(bufferingPolicy: .bufferingOldest(1))
        // The table holds only the continuation: holding the stream would keep its consumer's lifetime alive.
        let continuation = answers.continuation
        let opened = open(.stat) { answer in
            switch answer {
            case .stat(let stat): continuation.yield(.found(BridgeFileStat(stat)))
            case .refused(let reason): continuation.yield(.refused(TransferRefusal(reason)))
            case .gone, .chunk, .end: continuation.yield(.gone)
            }
            continuation.finish()
        }
        guard let transfer = opened else {
            return .gone
        }
        continuation.onTermination = { [weak self] _ in self?.forget(transfer) }
        send(.statFile(transfer: transfer, path: path))
        for await answer in answers.stream {
            return answer
        }
        return .gone
    }

    /// The bridge's read of `path`, refused as `changed` unless the file still matches `expected` and as `tooLarge`
    /// past `maxBytes`: each part is turned into the caller's own vocabulary by `part` as it arrives, so no task
    /// forwards it, and the stream finishes after the end, a refusal or `gone`.
    package func read<Part: Sendable>(
        _ path: String, expected: BridgeFileStat, maxBytes: Int64, as part: @escaping @Sendable (TransferRead) -> Part
    ) -> TrackedStream<Part> {
        let parts = TrackedStream<Part>.makeStream()
        // The table holds only the continuation, so releasing the stream ends the transfer.
        let continuation = parts.continuation
        let opened = open(.read) { answer in
            switch answer {
            case .chunk(let bytes):
                continuation.yield(part(.chunk(bytes)))
                return
            case .end(let size): continuation.yield(part(.end(size: size)))
            case .refused(let reason): continuation.yield(part(.refused(TransferRefusal(reason))))
            case .gone, .stat: continuation.yield(part(.gone))
            }
            continuation.finish()
        }
        guard let transfer = opened else {
            continuation.yield(part(.gone))
            continuation.finish()
            return parts.stream
        }
        continuation.onTermination = { [weak self] _ in self?.forget(transfer) }
        send(.readFile(transfer: transfer, path: path, expected: expected.relayStat, maxBytes: maxBytes))
        return parts.stream
    }

    /// Routes one answer of the bridge to its transfer. An answer that ends the transfer removes it first; one for a
    /// transfer that is not open (its caller stopped reading) is dropped.
    func receive(_ answer: TransferAnswer, for transfer: TransferID) {
        let deliver = table.withLock { table -> (@Sendable (TransferAnswer) -> Void)? in
            guard let open = table.open[transfer.value] else {
                return nil
            }
            if answer.ends(open.kind) {
                table.open[transfer.value] = nil
            }
            return open.deliver
        }
        guard let deliver else {
            Log.agentAccess.debug("a file answer for a transfer no longer open was dropped")
            return
        }
        deliver(answer)
    }

    /// The connection closed: every open transfer answers `gone`, and a later one answers `gone` at once.
    func close() {
        let open = table.withLock { table -> [OpenTransfer] in
            table.closed = true
            defer { table.open = [:] }
            return Array(table.open.values)
        }
        for transfer in open {
            transfer.deliver(.gone)
        }
    }

    /// How many transfers are open now.
    package var openCount: Int {
        table.withLock { $0.open.count }
    }

    /// Numbers and records a transfer, or answers `nil` once the connection closed.
    private func open(_ kind: TransferKind, deliver: @escaping @Sendable (TransferAnswer) -> Void) -> TransferID? {
        table.withLock { table -> TransferID? in
            guard !table.closed else {
                return nil
            }
            table.last &+= 1
            table.open[table.last] = OpenTransfer(kind: kind, deliver: deliver)
            return TransferID(table.last)
        }
    }

    /// The caller of `transfer` stopped reading, or its last answer arrived.
    private func forget(_ transfer: TransferID) {
        table.withLock { _ = $0.open.removeValue(forKey: transfer.value) }
    }
}

/// The connections' transfers by connection number (agent access 3.2, 7.7): a connection's transfers are listed from
/// its admission until it closes, so the framework finds the bridge of the connection a call came on, and finds none
/// once that connection is gone.
package final class BridgeTransferDirectory: Sendable {
    /// The most transfers `records` keeps; older ones are dropped first.
    package static let keptRecords = 256

    /// The open connections' transfers.
    private let connections = Mutex<[Int: ConnectionTransfers]>([:])
    /// What the relays were asked to stat and read, oldest first, at most `keptRecords`.
    private let log = Mutex<[BridgeTransferRecord]>([])

    /// An empty directory.
    package init() {}

    /// The transfers of connection `number`, or `nil` when it is not open.
    package func transfers(for number: Int) -> ConnectionTransfers? {
        connections.withLock { $0[number] }
    }

    /// How many connections are listed.
    package var connectionCount: Int {
        connections.withLock { $0.count }
    }

    /// Lists `transfers` as connection `number`'s.
    func list(_ transfers: ConnectionTransfers, as number: Int) {
        connections.withLock { $0[number] = transfers }
    }

    /// Connection `number` closed.
    func remove(_ number: Int) {
        connections.withLock { _ = $0.removeValue(forKey: number) }
    }

    /// Notes one finished stat or read through a relay (agent access 17.3's `bridgeTransfers`, AA-G21): its path and
    /// how it ended, never a byte of the file.
    package func note(_ record: BridgeTransferRecord) {
        log.withLock { log in
            log.append(record)
            if log.count > Self.keptRecords {
                log.removeFirst(log.count &- Self.keptRecords)
            }
        }
    }

    /// The stats and reads noted so far, oldest first.
    package var records: [BridgeTransferRecord] {
        log.withLock { $0 }
    }
}

/// One stat or read a relay was asked for (agent access 3.2 step 6, 17.3): which connection, which path and how it
/// ended, without the bytes read.
package struct BridgeTransferRecord: Sendable, Hashable {
    /// The connection the call came on.
    package let connection: Int
    /// The path the call named.
    package let path: String
    /// A stat or a read, and how it ended.
    package let transfer: BridgeTransferKind

    /// A record of its parts.
    package init(connection: Int, path: String, transfer: BridgeTransferKind) {
        self.connection = connection
        self.path = path
        self.transfer = transfer
    }
}

/// What one noted transfer was and how it ended.
package enum BridgeTransferKind: Sendable, Hashable {
    /// A stat, which found a file of this size, was refused, or lost its connection.
    case stat(BridgeTransferEnd)
    /// A read, which ended after this many bytes, was refused, or lost its connection.
    case read(BridgeTransferEnd)
}

/// How a noted stat or read ended.
package enum BridgeTransferEnd: Sendable, Hashable {
    /// It found or read this many bytes.
    case bytes(Int64)
    /// The bridge refused it.
    case refused(TransferRefusal)
    /// The connection closed first.
    case gone
}

/// What a stat through the bridge found (agent access 3.2 step 6).
package enum TransferStat: Sendable, Hashable {
    /// A regular file, with the identity the bridge read from the descriptor it opened.
    case found(BridgeFileStat)
    /// Refused, with the bridge's closed reason.
    case refused(TransferRefusal)
    /// The connection closed before the answer came.
    case gone
}

/// One part of a read through the bridge (agent access 3.2 step 6).
package enum TransferRead: Sendable, Hashable {
    /// The next bytes, at most one relay chunk.
    case chunk(Data)
    /// The read finished after this many bytes.
    case end(size: Int64)
    /// Refused or stopped, with the bridge's closed reason.
    case refused(TransferRefusal)
    /// The connection closed before the read ended.
    case gone
}

/// Why the bridge would not stat or read a file (agent access 3.2 step 6): the relay's closed set, so no path or system
/// error text crosses back.
package enum TransferRefusal: Sendable, Hashable, CaseIterable {
    /// Nothing exists at the path.
    case notFound
    /// The client's own rights do not allow opening it.
    case notPermitted
    /// Not a regular file.
    case notRegular
    /// Larger than the bound the agent named.
    case tooLarge
    /// Device, inode, size or modification time differ from what the user allowed.
    case changed

    /// The relay's reason.
    init(_ reason: FileRefusal) {
        switch reason {
        case .notFound: self = .notFound
        case .notPermitted: self = .notPermitted
        case .notRegular: self = .notRegular
        case .tooLarge: self = .tooLarge
        case .changed: self = .changed
        }
    }
}

/// A file's identity as the bridge's stat returned it (agent access 3.2, CR-W12-66): what the agent judges, shows in
/// the file step and asks the read to match.
package struct BridgeFileStat: Sendable, Hashable {
    /// The path with its folders' symbolic links resolved.
    package let resolvedPath: String
    /// The device.
    package let device: Int64
    /// The inode.
    package let inode: UInt64
    /// The size in bytes.
    package let size: Int64
    /// The modification time's whole seconds.
    package let modifiedSeconds: Int64
    /// The nanoseconds within that second.
    package let modifiedNanoseconds: Int64

    /// A stat from its parts.
    package init(resolvedPath: String, device: Int64, inode: UInt64, size: Int64, modifiedSeconds: Int64, modifiedNanoseconds: Int64) {
        self.resolvedPath = resolvedPath
        self.device = device
        self.inode = inode
        self.size = size
        self.modifiedSeconds = modifiedSeconds
        self.modifiedNanoseconds = modifiedNanoseconds
    }

    /// The relay's stat.
    init(_ stat: FileStat) {
        self.init(
            resolvedPath: stat.resolvedPath, device: stat.device, inode: stat.inode, size: stat.size, modifiedSeconds: stat.modifiedSeconds,
            modifiedNanoseconds: stat.modifiedNanoseconds)
    }

    /// The same identity as the relay's `readFile` carries it.
    var relayStat: FileStat {
        FileStat(
            resolvedPath: resolvedPath, device: device, inode: inode, size: size, modifiedSeconds: modifiedSeconds,
            modifiedNanoseconds: modifiedNanoseconds)
    }
}

/// One answer the bridge sent for a transfer, or the connection's close.
enum TransferAnswer: Sendable {
    /// `fileStat`.
    case stat(FileStat)
    /// `fileChunk`.
    case chunk(Data)
    /// `fileEnd`.
    case end(size: Int64)
    /// `fileRefused`.
    case refused(FileRefusal)
    /// The connection closed.
    case gone

    /// Whether this answer is the last of a transfer of `kind`: everything but a read's chunk is.
    func ends(_ kind: TransferKind) -> Bool {
        switch (self, kind) {
        case (.chunk, .read): false
        case (.stat, _), (.chunk, .stat), (.end, _), (.refused, _), (.gone, _): true
        }
    }
}

/// Whether a transfer is a stat or a read.
enum TransferKind: Sendable {
    /// `statFile`.
    case stat
    /// `readFile`.
    case read
}

/// One open transfer.
private struct OpenTransfer: Sendable {
    /// What was asked.
    let kind: TransferKind
    /// Hands an answer to the caller.
    let deliver: @Sendable (TransferAnswer) -> Void
}

/// The transfers of one connection.
private struct TransferTable: Sendable {
    /// The open transfers by number.
    var open: [UInt64: OpenTransfer] = [:]
    /// The last number given.
    var last: UInt64 = 0
    /// Whether the connection closed.
    var closed = false
}
