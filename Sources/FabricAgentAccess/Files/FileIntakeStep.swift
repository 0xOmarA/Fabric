package import FabricAPI
package import FabricCore
internal import FabricCrypto
internal import FabricJSON
package import FabricMCP
package import FabricRuntime
package import Foundation
internal import Synchronization
internal import FabricWork

/// Dispatch step 11 (agent access 5.9, 7.7): every `FileInput` argument of a call, before step 12 begins.
///
/// Base64 content is checked at its 4 MiB character cap before decoding, its decoded size against the limit, the
/// `upload` bucket and the daily byte quota are charged with its size, and it is staged; it never asks, because the
/// client read those bytes itself under its own file policy. A path is stat-ed through the client's bridge (nothing
/// read), its resolved location judged by `FileReadPolicy`, its size checked and charged, and then, while the grant asks
/// before sending files, the `file_from_this_mac` step decides: the call waits up to `wait_seconds` for the Allow and
/// otherwise answers with the step's waiting report. Only on Allow does the bridge read the file, refused as `changed`
/// when it no longer matches the identity the stat returned, and the chunks are encrypted into the account's staging
/// folder as they arrive (`StagingStream`), so no plaintext reaches disk. The read is one bridge transfer: one per
/// connection and two per process run at once (12.2), and one more is `busy` before the bridge reads a byte (and, when
/// the grant does not ask, before anything is charged, since the transfer then begins at the charge). A refusal
/// leaves steps 12 to 16 unrun and stores and submits nothing.
enum FileIntakeStep {
    /// The most bytes a file may have while the server's `m.upload.size` is unknown (7.7).
    static let maximumBytes: Int64 = 100 * 1_024 * 1_024
    /// The most bytes base64 content may decode to.
    static let maximumBase64Bytes: Int64 = 3 * 1_024 * 1_024
    /// The bytes the bridge sends per chunk (the relay's 256 KiB).
    static let chunkBytes = 256 * 1_024

    /// Takes in every `FileInput` field of `input` for the call; `waiting` when a file step is not yet allowed.
    static func run(
        _ fields: [FileField], call: FileIntakeCall, gateway: CommandGateway, services: FileServices
    ) async throws(ToolError) -> FileIntakeResult {
        var staged: [FieldName: StagedFileInput] = [:]
        var lastStep: AccessStepRow?
        for field in fields {
            switch field.input.source {
            case .base64(let text):
                guard text.utf8.count <= FileInput.maximumBase64Characters else {
                    throw .tooLarge(bytes: maximumBase64Bytes)
                }
                guard let bytes = Data(base64Encoded: text) else {
                    throw .invalidArgument(.invalid(JSONPointer.root.appending(.member(field.name)).appending(.member("base64")), .pattern))
                }
                let size = Int64(bytes.count)
                guard size <= maximumBase64Bytes else {
                    throw .tooLarge(bytes: maximumBase64Bytes)
                }
                try await charge(size, call: call, gateway: gateway, services: services)
                staged[field.name] = try stage(bytes, field: field, account: call.grant.account, services: services)
            case .path(let path):
                guard let transfers = services.transfers.transfers(for: call.connection) else {
                    throw .fileUnreadable(.clientGone)
                }
                let stat: BridgeFileStat
                switch await transfers.stat(path) {
                case .found(let found): stat = found
                case .refused(.tooLarge): throw .tooLarge(bytes: maximumBytes)
                case .refused(.unreadable(let reason)): throw .fileUnreadable(reason)
                }
                if case .refused(let rule) = services.policy.verdict(resolvedPath: stat.resolvedPath, device: stat.device) {
                    throw .fileNotAllowed(rule)
                }
                guard stat.size <= maximumBytes else {
                    throw .tooLarge(bytes: maximumBytes)
                }
                switch call.grant.files {
                case .askEachTime:
                    try await charge(stat.size, call: call, gateway: gateway, services: services)
                    let row = try await fileStep(stat, path: path, field: field, call: call, gateway: gateway)
                    guard row.state == .allowed else {
                        return .waiting(row)
                    }
                    lastStep = row
                    staged[field.name] = try await services.transfersRunning.during(call.connection) { () throws(ToolError) in
                        try await read(path, stat: stat, field: field, transfers: transfers, call: call, services: services)
                    }
                case .sendWithoutAsking:
                    staged[field.name] = try await services.transfersRunning.during(call.connection) { () throws(ToolError) in
                        try await charge(stat.size, call: call, gateway: gateway, services: services)
                        return try await read(path, stat: stat, field: field, transfers: transfers, call: call, services: services)
                    }
                }
            }
        }
        return .taken(StagedFiles(staged), step: lastStep)
    }

    /// The `upload` bucket, then the daily byte quota, charged with `size`.
    private static func charge(_ size: Int64, call: FileIntakeCall, gateway: CommandGateway, services: FileServices) async throws(ToolError) {
        if case .refused(let delay) = await gateway.limiter.take(.upload, for: call.client) {
            throw .rateLimited(retryAfter: delay)
        }
        if case .refused(let delay) = await services.quota.charge(bytes: size, client: call.client, account: call.grant.account) {
            throw .rateLimited(retryAfter: delay)
        }
    }

    /// The `file_from_this_mac` step for the file, stored or joined and followed up to the call's wait.
    private static func fileStep(
        _ stat: BridgeFileStat, path: String, field: FileField, call: FileIntakeCall, gateway: CommandGateway
    ) async throws(ToolError) -> AccessStepRow {
        let url = URL(fileURLWithPath: path)
        var rows = [
            StepRow(label: .file, value: .data(url.lastPathComponent)), StepRow(label: .folder, value: .data(url.deletingLastPathComponent().path)),
        ]
        if let room = call.room {
            rows.append(StepRow(label: .to, value: .room(room)))
        }
        let step: FabricStep
        do {
            step = try FabricStep(
                kind: .fileFromThisMac, template: try StepTemplate("{client} wants to send a file from this Mac ({size})."),
                slots: [.client, .size(bytes: stat.size)], rows: rows, preparedCommand: .hidden, confirm: .allow, confirmStyle: .standard)
        } catch {
            throw .internalFault(FaultReference.logged("the file step's template was refused"))
        }
        let approval = FileReadApproval(
            actionClass: call.actionClass, room: call.room, device: stat.device, inode: String(stat.inode), size: stat.size,
            modifiedSeconds: stat.modifiedSeconds, modifiedNanoseconds: stat.modifiedNanoseconds)
        let stored = try await gateway.storeFileStep(
            step, approval: approval, arguments: try digest(path: path, stat: stat),
            call: FileStepCall(client: call.client, clientName: call.clientName, grant: call.grant, tool: call.tool))
        return try await gateway.followStep(stored.row, wait: call.wait)
    }

    /// The file step's argument digest (7.7): the path and the file's device, inode, size and modification time, so a
    /// changed file asks again.
    static func digest(path: String, stat: BridgeFileStat) throws(ToolError) -> ArgumentDigest {
        try CommandIdentity.digest(
            of: [
                "path": .string(path), "device": .number(JSONNumber(stat.device)), "inode": .string(String(stat.inode)),
                "size": .number(JSONNumber(stat.size)), "modified_seconds": .number(JSONNumber(stat.modifiedSeconds)),
                "modified_nanoseconds": .number(JSONNumber(stat.modifiedNanoseconds)),
            ])
    }

    /// Reads the file through the bridge into a staged ciphertext, one chunk at a time.
    private static func read(
        _ path: String, stat: BridgeFileStat, field: FileField, transfers: any BridgeFileTransfers, call: FileIntakeCall, services: FileServices
    ) async throws(ToolError) -> StagedFileInput {
        let folder = try services.staging.folder(for: call.grant.account)
        var stream: StagingStream
        do {
            stream = try StagingStream(in: folder, census: services.staging.census)
        } catch {
            throw .accountUnavailable(error == .full ? .storageFull : .storage)
        }
        var reader = transfers.read(path, expected: stat, maxBytes: maximumBytes).makeAsyncIterator()
        while true {
            switch await reader.next() {
            case .chunk(let bytes):
                do {
                    try stream.write(Array(bytes))
                } catch {
                    throw .accountUnavailable(error == .full ? .storageFull : .storage)
                }
            case .end:
                do {
                    let staged = try stream.finish()
                    return StagedFileInput(staged: staged, folder: folder, name: field.input.name, mimeType: field.input.mimeType)
                } catch {
                    throw .accountUnavailable(error == .full ? .storageFull : .storage)
                }
            case .refused(.tooLarge):
                stream.discard()
                throw .tooLarge(bytes: maximumBytes)
            case .refused(.unreadable(let reason)):
                stream.discard()
                throw .fileUnreadable(reason)
            case nil:
                stream.discard()
                throw .fileUnreadable(.clientGone)
            }
        }
    }

    /// Stages base64 bytes.
    private static func stage(_ bytes: Data, field: FileField, account: AccountKey, services: FileServices) throws(ToolError) -> StagedFileInput {
        let folder = try services.staging.folder(for: account)
        do {
            let staged = try StagingWriter.stage(MemoryByteSource(data: bytes), in: folder, census: services.staging.census)
            return StagedFileInput(staged: staged, folder: folder, name: field.input.name, mimeType: field.input.mimeType)
        } catch {
            throw .accountUnavailable(error == .full ? .storageFull : .storage)
        }
    }
}

/// One `FileInput` field of a call's input.
struct FileField: Sendable {
    /// The field's name.
    let name: FieldName
    /// Its value.
    let input: FileInput
}

/// What step 11 needs of the call.
struct FileIntakeCall: Sendable {
    /// The calling client.
    let client: ClientKey
    /// Its measured display name, which the step notice names.
    let clientName: String
    /// The resolved account's grant.
    let grant: AccessGrant
    /// The tool.
    let tool: ToolName
    /// The tool's class, which takes files.
    let actionClass: ActionClass
    /// The conversation a room gate resolved, which the step names.
    let room: RoomId?
    /// The connection the call came on, whose bridge reads the file.
    let connection: Int
    /// How long the call waits for the file step's answer.
    let wait: Duration
}

/// What step 11 left.
enum FileIntakeResult: Sendable {
    /// Every file is staged; `step` is the last file step allowed, whose command identity the call's command takes.
    case taken(StagedFiles, step: AccessStepRow?)
    /// A file step is not allowed yet: the call answers with its waiting report.
    case waiting(AccessStepRow)
}

/// The files step 11 staged for a call (agent access 7.7), which the body takes by field. A staged file the plan does
/// not take is deleted at the end of the call (step 16).
package final class StagedFiles: Sendable {
    /// The staged files by field and whether the body took each.
    private let files: Mutex<[FieldName: TakenFile]>

    /// Files staged by field.
    init(_ staged: [FieldName: StagedFileInput]) {
        files = Mutex(staged.mapValues { TakenFile(file: $0, taken: false) })
    }

    /// No files.
    static func none() -> StagedFiles {
        StagedFiles([:])
    }

    /// Takes the file of `field` for the plan: once taken it is the plan's to send, and step 16 leaves it.
    package func take(_ field: FieldName) -> StagedFileInput? {
        files.withLock { files in
            guard let entry = files[field] else {
                return nil
            }
            files[field] = TakenFile(file: entry.file, taken: true)
            return entry.file
        }
    }

    /// Step 16: deletes every staged file the plan did not take; how many were deleted.
    @discardableResult
    func releaseUntaken() -> Int {
        let untaken = files.withLock { files in
            let left = files.values.filter { !$0.taken }.map(\.file)
            files = files.filter(\.value.taken)
            return left
        }
        for file in untaken {
            file.staged.remove()
        }
        return untaken.count
    }
}

/// One staged file and whether the body took it.
private struct TakenFile: Sendable {
    /// The file.
    let file: StagedFileInput
    /// Whether the body took it.
    let taken: Bool
}

/// One file staged for a body (agent access 7.7): the ciphertext in the account's staging folder and the model's hints.
package struct StagedFileInput: Sendable, Equatable {
    /// The staged ciphertext.
    package let staged: StagedCiphertext
    /// The account's staging folder it is in, where a body's `AttachmentPreparer` stages what it prepares from it.
    package let folder: AccountFolder
    /// The name the model suggested.
    package let name: String?
    /// The MIME type the model suggested.
    package let mimeType: String?
}

/// What step 11 uses beyond the gateway (agent access 7.7): the location table, the daily byte quota (persisted by
/// W12.7d), each connection's bridge transfers, the transfer bound (12.2) and the accounts' staging folders.
package struct FileServices: Sendable {
    /// The bridge reads running, bounded per connection and per process; shared by every copy of these services.
    let transfersRunning = FileTransferSlots()
    /// The refused locations.
    let policy: FileReadPolicy
    /// The daily byte quota.
    let quota: any UploadQuota
    /// Each connection's bridge transfers.
    let transfers: any FileTransferSource
    /// The accounts' staging folders.
    let staging: any StagingFolders

    /// Services from their parts.
    package init(policy: FileReadPolicy, quota: any UploadQuota, transfers: any FileTransferSource, staging: any StagingFolders) {
        self.policy = policy
        self.quota = quota
        self.transfers = transfers
        self.staging = staging
    }
}

/// The daily byte quota of uploads (agent access 12.1), charged at step 11 with the file's size; W12.7d persists it in
/// `agent.sqlite`'s `access_quota`.
package protocol UploadQuota: Sendable {
    /// Charges `bytes` to `client` on `account`, or refuses with the delay until the quota allows them.
    func charge(bytes: Int64, client: ClientKey, account: AccountKey) async -> RateDecision
}

/// Where the framework finds a connection's bridge transfers (agent access 3.2, 7.7): the `statFile` and `readFile`
/// frames of the connection's relay, which `RelayFileTransfers` adapts in production. `nil` for a connection that is
/// no longer served.
package protocol FileTransferSource: Sendable {
    /// The transfers of `connection`.
    func transfers(for connection: Int) -> (any BridgeFileTransfers)?
}

/// One connection's bridge transfers (agent access 3.2 step 6): the bridge reads with the client's own rights.
package protocol BridgeFileTransfers: Sendable {
    /// What is at `path`, reading nothing.
    func stat(_ path: String) async -> BridgeStatAnswer
    /// The file's chunks, refused as `changed` unless it still matches `expected`, and as too large past `maxBytes`.
    func read(_ path: String, expected: BridgeFileStat, maxBytes: Int64) -> TrackedStream<BridgeReadPart>
}

/// What the bridge's stat found (agent access 3.2).
package enum BridgeStatAnswer: Sendable, Hashable {
    /// A regular file.
    case found(BridgeFileStat)
    /// Refused with a closed reason, as a read is.
    case refused(BridgeReadRefusal)
}

/// One part of a bridge read.
package enum BridgeReadPart: Sendable, Hashable {
    /// The next bytes.
    case chunk(Data)
    /// The read finished after this many bytes.
    case end(size: Int64)
    /// The read stopped, with why.
    case refused(BridgeReadRefusal)
}

/// Why a bridge stat or read stopped.
package enum BridgeReadRefusal: Sendable, Hashable {
    /// Over the bound the agent named.
    case tooLarge
    /// Unreadable, with the closed reason.
    case unreadable(FileReadRefusal)
}

/// The accounts' staging folders (DC 12.5) and the census staging counts in.
package protocol StagingFolders: Sendable {
    /// The census.
    var census: ResourceCensus { get }
    /// The staging folder of `account`; an account whose directory is gone is `account_unavailable`.
    func folder(for account: AccountKey) throws(ToolError) -> AccountFolder
}
