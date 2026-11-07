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
        directory.transfers(for: connection).map { RelayConnectionFiles(transfers: $0, directory: directory, connection: connection) }
    }
}

/// One connection's transfers in step 11's vocabulary: the relay's refusals mapped onto `BridgeReadRefusal`, and a
/// connection that closed mid-transfer onto `client_gone`. Each stat and read is noted in the directory when it ends
/// (17.3's `bridgeTransfers`), with its path and size but none of its bytes.
struct RelayConnectionFiles: BridgeFileTransfers {
    /// The connection's transfers.
    let transfers: ConnectionTransfers
    /// Where each transfer is noted.
    let directory: BridgeTransferDirectory
    /// The connection's number.
    let connection: Int

    /// The bridge's stat of `path`.
    func stat(_ path: String) async -> BridgeStatAnswer {
        let answer = await transfers.stat(path)
        let end: BridgeTransferEnd
        switch answer {
        case .found(let stat): end = .bytes(stat.size)
        case .refused(let reason): end = .refused(reason)
        case .gone: end = .gone
        }
        directory.note(BridgeTransferRecord(connection: connection, path: path, transfer: .stat(end)))
        switch answer {
        case .found(let stat): return .found(stat)
        case .refused(let reason): return .refused(Self.refusal(reason))
        case .gone: return .refused(.unreadable(.clientGone))
        }
    }

    /// The bridge's read of `path`, its parts mapped as they arrive and its end noted.
    func read(_ path: String, expected: BridgeFileStat, maxBytes: Int64) -> TrackedStream<BridgeReadPart> {
        let directory = directory
        let connection = connection
        return transfers.read(path, expected: expected, maxBytes: maxBytes) { part in
            let note = { (end: BridgeTransferEnd) in directory.note(BridgeTransferRecord(connection: connection, path: path, transfer: .read(end))) }
            switch part {
            case .chunk(let bytes):
                return .chunk(bytes)
            case .end(let size):
                note(.bytes(size))
                return .end(size: size)
            case .refused(let reason):
                note(.refused(reason))
                return .refused(Self.refusal(reason))
            case .gone:
                note(.gone)
                return .refused(.unreadable(.clientGone))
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
