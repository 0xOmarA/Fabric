internal import FabricCore
package import FabricMCP

/// The production `FileTransferSource` (agent access 3.2 step 6, 7.7): the bridge transfers of the connection a call
/// came on, as the MCP server lists them while that connection is served, so step 11 stats and reads a path with the
/// client's own rights through the relay's `statFile` and `readFile` frames. A connection that closed has none, which
/// step 11 answers `file_unreadable(client_gone)`.
///
/// ```swift
/// let directory = BridgeTransferDirectory()
/// let files = FileServices(policy: policy, quota: quota, transfers: RelayFileTransfers(directory: directory), staging: staging)
/// let server = MCPServer(listener: listener, handler: access, transfers: directory)
/// ```
package struct RelayFileTransfers: FileTransferSource {
    /// The served connections' transfers.
    private let directory: BridgeTransferDirectory

    /// The transfers `directory` lists.
    package init(directory: BridgeTransferDirectory) {
        self.directory = directory
    }

    /// The transfers of `connection` while it is served.
    package func transfers(for connection: Int) -> (any BridgeFileTransfers)? {
        directory.transfers(for: connection).map(RelayConnectionFiles.init(transfers:))
    }
}

/// One connection's transfers in step 11's vocabulary: the relay's refusals mapped onto `BridgeReadRefusal`, and a
/// connection that closed mid-transfer onto `client_gone`.
struct RelayConnectionFiles: BridgeFileTransfers {
    /// The connection's transfers.
    let transfers: ConnectionTransfers

    /// The bridge's stat of `path`.
    func stat(_ path: String) async -> BridgeStatAnswer {
        switch await transfers.stat(path) {
        case .found(let stat): .found(stat)
        case .refused(let reason): .refused(Self.refusal(reason))
        case .gone: .refused(.unreadable(.clientGone))
        }
    }

    /// The bridge's read of `path`, its parts mapped as they arrive.
    func read(_ path: String, expected: BridgeFileStat, maxBytes: Int64) -> TrackedStream<BridgeReadPart> {
        transfers.read(path, expected: expected, maxBytes: maxBytes) { part in
            switch part {
            case .chunk(let bytes): .chunk(bytes)
            case .end(let size): .end(size: size)
            case .refused(let reason): .refused(Self.refusal(reason))
            case .gone: .refused(.unreadable(.clientGone))
            }
        }
    }

    /// The relay's closed refusal as step 11 reads it: over the bound is `too_large`, the rest `file_unreadable`.
    private static func refusal(_ reason: TransferRefusal) -> BridgeReadRefusal {
        switch reason {
        case .tooLarge: .tooLarge
        case .notFound: .unreadable(.notFound)
        case .notPermitted: .unreadable(.notPermitted)
        case .notRegular: .unreadable(.notRegular)
        case .changed: .unreadable(.changed)
        }
    }
}
