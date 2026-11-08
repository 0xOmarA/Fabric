import FabricCore
import FabricMCP
import FabricMCPRelay
import Foundation
import Synchronization
import Testing

extension FabricMCPSuite {
    /// The agent's half of the bridge's file transfers (agent access 3.2 step 6, 7.7): a served connection lists its
    /// transfers, each `statFile` and `readFile` it sends is numbered, the bridge's `fileStat`, `fileChunk`, `fileEnd`
    /// and `fileRefused` frames reach the transfer they name in order, the connection's close ends every open transfer
    /// and delists it, and a caller that stops reading leaves nothing open.
    @Suite struct BridgeTransferTests {
        /// The identity the bridge's stat answers.
        private static let identity = BridgeFileStat(
            resolvedPath: "/Users/alice/a.txt", device: 1, inode: 2, size: 3, modifiedSeconds: 4, modifiedNanoseconds: 5)
        /// The same identity as the relay carries it.
        private static let relayIdentity = FileStat(
            resolvedPath: "/Users/alice/a.txt", device: 1, inode: 2, size: 3, modifiedSeconds: 4, modifiedNanoseconds: 5)

        /// A stat and a read each get the answers of their own transfer, in order; an answer for a transfer that is not
        /// open is dropped; nothing stays open.
        @Test func bridgeAnswersReachTheTransferTheyName() async throws {
            // Arrange
            let directory = BridgeTransferDirectory()
            let client = RigClient(transfers: directory)
            let parts = PartLog()

            // Act
            let (stat, statFrame, readFrame, transfers, reading) = try await withServer(client) { client in
                client.send(modern("1", "no/such/method"))
                _ = await client.nextLine()
                let transfers = try #require(directory.transfers(for: 1))
                async let stat = transfers.stat("/Users/alice/a.txt")
                let statFrame = try #require(await client.nextFrame())
                let reading = transfers.read("/Users/alice/a.txt", expected: Self.identity, maxBytes: 10) { parts.record($0) }
                let readFrame = try #require(await client.nextFrame())
                guard case .statFile(let statTransfer, _) = statFrame, case .readFile(let readTransfer, _, _, _) = readFrame else {
                    Issue.record("no stat and read frames")
                    return (TransferStat.gone, statFrame, readFrame, transfers, reading)
                }
                client.connection.push(.fileChunk(transfer: TransferID(999), bytes: Data("x".utf8)))
                client.connection.push(.fileStat(transfer: statTransfer, stat: Self.relayIdentity))
                client.connection.push(.fileChunk(transfer: readTransfer, bytes: Data("ab".utf8)))
                client.connection.push(.fileChunk(transfer: readTransfer, bytes: Data("c".utf8)))
                client.connection.push(.fileEnd(transfer: readTransfer, size: 3))
                client.drop()
                return (await stat, statFrame, readFrame, transfers, reading)
            }

            // Assert
            withExtendedLifetime(reading) {}
            guard case .statFile(let statTransfer, let path) = statFrame, case .readFile(let readTransfer, let readPath, let expected, let maxBytes) = readFrame
            else {
                Issue.record("no stat and read frames")
                return
            }
            #expect(path == "/Users/alice/a.txt")
            #expect(readPath == "/Users/alice/a.txt")
            #expect(expected == Self.relayIdentity)
            #expect(maxBytes == 10)
            #expect(statTransfer != readTransfer)
            #expect(stat == .found(Self.identity))
            #expect(parts.all == [.chunk(Data("ab".utf8)), .chunk(Data("c".utf8)), .end(size: 3)])
            #expect(transfers.openCount == 0)
        }

        /// A refusal ends its transfer with the bridge's closed reason.
        @Test func refusalEndsTheTransferWithItsReason() async throws {
            // Arrange
            let directory = BridgeTransferDirectory()
            let client = RigClient(transfers: directory)
            let parts = PartLog()

            // Act
            let (transfers, reading) = try await withServer(client) { client in
                client.send(modern("1", "no/such/method"))
                _ = await client.nextLine()
                let transfers = try #require(directory.transfers(for: 1))
                let reading = transfers.read("/Users/alice/a.txt", expected: Self.identity, maxBytes: 10) { parts.record($0) }
                guard case .readFile(let transfer, _, _, _) = await client.nextFrame() else {
                    Issue.record("no read frame")
                    return (transfers, reading)
                }
                client.connection.push(.fileRefused(transfer: transfer, reason: .changed))
                client.drop()
                return (transfers, reading)
            }

            // Assert
            withExtendedLifetime(reading) {}
            #expect(parts.all == [.refused(.changed)])
            #expect(transfers.openCount == 0)
        }

        /// The connection's close ends a read in progress with `gone` after the chunks that came, delists the
        /// connection, and answers a later read `gone` at once.
        @Test func closedConnectionEndsItsTransfersAndIsDelisted() async throws {
            // Arrange
            let directory = BridgeTransferDirectory()
            let client = RigClient(transfers: directory)
            let parts = PartLog()
            let lateParts = PartLog()

            // Act
            let (transfers, reading) = try await withServer(client) { client in
                client.send(modern("1", "no/such/method"))
                _ = await client.nextLine()
                let transfers = try #require(directory.transfers(for: 1))
                let reading = transfers.read("/Users/alice/a.txt", expected: Self.identity, maxBytes: 10) { parts.record($0) }
                guard case .readFile(let transfer, _, _, _) = await client.nextFrame() else {
                    Issue.record("no read frame")
                    return (transfers, reading)
                }
                client.connection.push(.fileChunk(transfer: transfer, bytes: Data("ab".utf8)))
                client.drop()
                return (transfers, reading)
            }
            let late = transfers.read("/Users/alice/b.txt", expected: Self.identity, maxBytes: 10) { lateParts.record($0) }

            // Assert
            withExtendedLifetime(reading) {}
            withExtendedLifetime(late) {}
            #expect(parts.all == [.chunk(Data("ab".utf8)), .gone])
            #expect(directory.transfers(for: 1) == nil)
            #expect(directory.connectionCount == 0)
            #expect(lateParts.all == [.gone])
            #expect(transfers.openCount == 0)
        }

        /// Reads whose streams are released and a stat whose caller is cancelled leave no transfer open: the count is
        /// exactly what is held, and 0 once nothing is.
        @Test func callerThatStopsReadingLeavesNothingOpen() async throws {
            // Arrange
            let directory = BridgeTransferDirectory()
            let client = RigClient(transfers: directory)

            // Act
            let (whileHeld, afterReleased, statAnswer, afterCancelled) = try await withServer(client) { client in
                client.send(modern("1", "no/such/method"))
                _ = await client.nextLine()
                let transfers = try #require(directory.transfers(for: 1))
                let whileHeld: Int
                do {
                    let reads = (0..<4).map { _ in transfers.read("/Users/alice/a.txt", expected: Self.identity, maxBytes: 10) { $0 } }
                    whileHeld = transfers.openCount
                    withExtendedLifetime(reads) {}
                }
                let afterReleased = transfers.openCount
                for _ in 0..<4 {
                    _ = await client.nextFrame()
                }
                let stat = Task { await transfers.stat("/Users/alice/a.txt") }
                _ = await client.nextFrame()
                stat.cancel()
                let statAnswer = await stat.value
                return (whileHeld, afterReleased, statAnswer, transfers.openCount)
            }

            // Assert
            #expect(whileHeld == 4)
            #expect(afterReleased == 0)
            #expect(statAnswer == .gone)
            #expect(afterCancelled == 0)
        }
    }
}

/// The parts a read delivered, recorded as the transfer hands them over, so a test reads them after the connection
/// ended without waiting on the stream.
private final class PartLog: Sendable {
    /// The parts in order.
    private let parts = Mutex<[TransferRead]>([])

    /// Records `part` and passes it on.
    func record(_ part: TransferRead) -> TransferRead {
        parts.withLock { $0.append(part) }
        return part
    }

    /// Every part so far.
    var all: [TransferRead] {
        parts.withLock { $0 }
    }
}
