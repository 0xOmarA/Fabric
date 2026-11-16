import FabricAPI
import FabricCore
import FabricProtocol
import FabricSync
import Synchronization
import Testing

/// An agent's attachment read asks the request layer to cut its answer one byte past its own 4 MiB (hostile-input
/// audit A11), and a cut answer reaches the program in the read's own words, `tooLarge` with at least that many
/// bytes, never as a protocol violation. A bound of the request's kind that cuts first (a server that advertises a
/// smaller upload limit) is reported the same way. The download itself over tuwunel is
/// `AgentAttachmentInteropTests/attachmentReadsDecryptInMemoryOnly`.
struct AttachmentReadLimitTests {
    /// The read sends its own limit, and a cut at that limit (or at a smaller one) is `tooLarge` one byte past it.
    @Test(arguments: [AttachmentReads.limit, 1_048_576 + 1_000])
    func cutAnswerIsTooLargeOneBytePastTheCut(cut: Int) async throws {
        // Arrange
        let sender = CuttingSender(cut: cut)
        let reads = AttachmentReads(sender: sender, scope: .account(try AccountKey("00112233445566778899aabbccddeeff"))) { .authenticated }

        // Act
        let uri = try MxcUri("mxc://example.org/large")
        let refused: Int64?
        do {
            _ = try await reads.read(.plain(uri), trace: .random())
            refused = nil
        } catch {
            if case .tooLarge(let bytes) = error { refused = bytes } else { refused = nil }
        }

        // Assert
        #expect(sender.limits == [.atMost(bytes: AttachmentReads.limit)])
        #expect(refused == Int64(cut) + 1)
    }
}

/// A sender whose every answer the request layer cut at `cut` bytes, recording the limit each read asked for.
private final class CuttingSender: RequestSender {
    /// Where the answers were cut.
    let cut: Int
    /// The limits asked for.
    private let asked = Mutex<[AnswerLimit]>([])

    /// A sender cutting at `cut`.
    init(cut: Int) {
        self.cut = cut
    }

    /// The limits asked for, in order.
    var limits: [AnswerLimit] {
        asked.withLock { $0 }
    }

    /// Records the limit and fails as cut.
    func send<E: Endpoint>(_ endpoint: E, scope: RequestScope, options: SendOptions) async throws(NetworkFailure) -> Received<E.Response> {
        asked.withLock { $0.append(options.answerLimit) }
        throw .protocolViolation(.tooLarge(limit: cut))
    }

    /// The same as `send`.
    func read<E: ReadEndpoint>(_ endpoint: E, scope: RequestScope, options: ReadOptions) async throws(NetworkFailure) -> Received<E.Response> {
        try await send(endpoint, scope: scope, options: options.base)
    }
}
