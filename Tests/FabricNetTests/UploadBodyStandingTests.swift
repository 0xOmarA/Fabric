import FabricAPI
import FabricCore
import FabricNet
import Foundation
import Testing

/// What a cancel reads of a running upload's body (`RequestCoordinator.bodyStanding(of:)`, DC 12.7): the bytes the
/// transport has written by its own count, not only those its progress reports brought so far. URL loading counts the
/// bytes it wrote (`countOfBytesSent`) before its `didSendBodyData` callback reaches the board on its own queue, so a
/// body that had gone whole when the user cancelled read as still on its way whenever the callback came late: the
/// window then dropped the message without a word while the server stored the file (CancelUploadCapabilityTests failed
/// or passed on that order).
struct UploadBodyStandingTests {
    /// The transport wrote the whole body and has reported none of it: the body has gone whole.
    @Test func aBodyWrittenWholeReadsWholeBeforeItsReportArrives() async throws {
        // Arrange
        let fixture = try CoordinatorFixture()
        let (exchange, transfer) = try await Self.upload(on: fixture)

        // Act
        let beforeAnyByte = fixture.coordinator.bodyStanding(of: transfer)
        exchange.wrote(Self.size)
        let written = fixture.coordinator.bodyStanding(of: transfer)
        exchange.respond(status: 200)

        // Assert
        #expect(beforeAnyByte == .partlySent)
        #expect(written == .wholeBodySent)
    }

    /// Part of the body written, part reported: still on its way; a later report of the whole body reads whole.
    @Test func aBodyPartlyWrittenReadsPartlySent() async throws {
        // Arrange
        let fixture = try CoordinatorFixture()
        let (exchange, transfer) = try await Self.upload(on: fixture)

        // Act
        exchange.wrote(Self.size / 2)
        exchange.sent(Self.size / 4)
        let partly = fixture.coordinator.bodyStanding(of: transfer)
        exchange.sent(Self.size)
        let reported = fixture.coordinator.bodyStanding(of: transfer)
        exchange.respond(status: 200)

        // Assert
        #expect(partly == .partlySent)
        #expect(reported == .wholeBodySent)
    }

    /// The body's size.
    static let size: Int64 = 17_000

    /// Starts an upload of `size` bytes to a created media ID on `fixture` and returns its exchange once the transport
    /// has it and the coordinator waits for its answer, with the transfer it reports under.
    static func upload(on fixture: CoordinatorFixture) async throws -> (ScriptedExchange, TransferID) {
        let file = StagedFile(url: URL(filePath: "/staged/fabric-body-standing.bin"), byteCount: UInt64(size))
        let endpoint = UploadContentToMXC(serverName: try ServerName("fabric.test"), mediaId: "abc", file: file)
        let transfer = TransferID(owner: "intent-1", part: .original)
        _ = fixture.call { () throws(NetworkFailure) in
            try await fixture.coordinator.upload(
                UploadRequest(scope: fixture.scope, operation: .toCreated(endpoint), options: fixture.options()), progress: transfer)
        }
        let exchange = await fixture.transport.next()
        await fixture.settle()
        return (exchange, transfer)
    }
}
