import FabricAPI
import FabricCore
@testable import FabricRuntime
import Foundation
import Synchronization
import Testing

/// How the account's uploads and downloads, as the production `AccountTransfers` reports them, teach the account's
/// restriction watch (client-server API "Account locking" and "Account suspension"; CR-W0-17, CR-W0-18): an upload
/// refused with `M_USER_SUSPENDED` marks the account suspended, and only a later answer of an upload to the same
/// media ID proves the suspension lifted; a lock lifts when a download the account's token authenticates is answered,
/// never when an unauthenticated legacy download is. The same uploads teach the account's resource-limit watch
/// (CR-W6-16): an upload refused with `M_RESOURCE_LIMIT_EXCEEDED` makes the account `resourceLimited`, and a later upload
/// the server answers, which changes the server's state, proves the limit lifted.
@Suite
struct AccountTransfersTests {
    /// The media ID the refused upload goes to.
    static let refusedUpload = try! MxcUri("mxc://fabric.test/refused")
    /// Another media ID of the account.
    static let otherUpload = try! MxcUri("mxc://fabric.test/other")

    /// An upload refused with `M_USER_SUSPENDED` marks the account suspended; an upload to another media ID answered
    /// afterwards proves nothing, and the refused upload answered again lifts the suspension and wakes the owner's
    /// release once.
    @Test func suspensionLiftsWhenTheRefusedUploadIsAnsweredAgain() async throws {
        // Arrange
        let rig = TransfersRig()
        rig.base.script([.refuse(.suspended), .answer, .answer])
        _ = try? await rig.transfers.upload(Self.upload(to: Self.refusedUpload, as: rig.account), progress: Self.progress)
        let whileSuspended = rig.watch.current
        _ = try await rig.transfers.upload(Self.upload(to: Self.otherUpload, as: rig.account), progress: Self.progress)
        let afterAnotherUpload = rig.watch.current

        // Act
        _ = try await rig.transfers.upload(Self.upload(to: Self.refusedUpload, as: rig.account), progress: Self.progress)

        // Assert
        #expect(whileSuspended == .restricted(.suspended))
        #expect(afterAnotherUpload == .restricted(.suspended))
        #expect(rig.watch.current == .unrestricted)
        #expect(rig.watch.lifts.generation == 1)
    }

    /// An upload refused with `M_RESOURCE_LIMIT_EXCEEDED` makes the account `resourceLimited` with the error's contact and
    /// message, waiting for the user; an upload to another media ID answered afterwards, a state change the limit would
    /// have refused, clears it.
    @Test func uploadRefusedForAResourceLimitLimitsTheAccountUntilAnotherUploadIsAnswered() async throws {
        // Arrange
        let rig = TransfersRig()
        rig.base.script([.limit(Self.limit), .answer])
        _ = try? await rig.transfers.upload(Self.upload(to: Self.refusedUpload, as: rig.account), progress: Self.progress)
        let whileLimited = rig.limits.current

        // Act
        _ = try await rig.transfers.upload(Self.upload(to: Self.otherUpload, as: rig.account), progress: Self.progress)

        // Assert
        #expect(whileLimited == .problem(.resourceLimited(Self.limit, retry: .awaitingUser)))
        #expect(rig.limits.current == .clear)
    }

    /// A download refused with `M_USER_LOCKED` marks the account locked; a legacy download, which carries no token,
    /// answered afterwards proves nothing, and an authenticated download answered lifts the lock.
    @Test func lockLiftsOnlyWhenADownloadTheTokenAuthenticatesIsAnswered() async throws {
        // Arrange
        let rig = TransfersRig()
        rig.base.script([.refuse(.locked), .answer, .answer])
        let authenticated = MediaLocator(generation: .authenticated).download(Self.otherUpload, name: .serverChoice)
        let legacy = MediaLocator(generation: .legacy).download(Self.otherUpload, name: .serverChoice)
        _ = try? await rig.download(authenticated)
        let whileLocked = rig.watch.current
        _ = try await rig.download(legacy)
        let afterALegacyDownload = rig.watch.current

        // Act
        _ = try await rig.download(authenticated)

        // Assert
        #expect(whileLocked == .restricted(.locked))
        #expect(afterALegacyDownload == .restricted(.locked))
        #expect(rig.watch.current == .unrestricted)
        #expect(rig.watch.lifts.generation == 1)
    }

    /// The limit the scripted engine refuses with.
    static let limit = ResourceLimit(adminContact: UserText("mailto:admin@example.org"), message: UserText("Media quota reached"))

    /// The progress identity of every transfer here.
    static let progress = TransferID(owner: "transfer", part: .original)

    /// An upload of `account` to the created media ID `uri`.
    static func upload(to uri: MxcUri, as account: AccountKey) -> UploadRequest {
        let file = StagedFile(url: URL(filePath: "/staged/fabric-transfer-test.bin"), byteCount: 5)
        return UploadRequest(
            scope: .account(account), operation: .toCreated(UploadContentToMXC(serverName: uri.server, mediaId: uri.mediaId, file: file)),
            options: SendOptions(trace: .random()))
    }
}

/// The production transfer sender over a scripted transfer engine, reporting to a fresh watch.
private struct TransfersRig {
    /// The watched account.
    let account = try! AccountKey("0123456789abcdef0123456789abcdef")
    /// The scripted engine.
    let base = ScriptedTransfers()
    /// The restriction watch under test.
    let watch: AccountRestrictionWatch
    /// The resource-limit watch under test.
    let limits: ResourceLimitWatch
    /// The sender under test.
    let transfers: AccountTransfers

    /// A rig with an empty script.
    init() {
        watch = AccountRestrictionWatch(account: account)
        limits = ResourceLimitWatch(account: account)
        transfers = AccountTransfers(base: base, restrictions: watch, limits: limits)
    }

    /// Downloads `download` as the account.
    func download(_ download: MediaDownload) async throws(NetworkFailure) -> DownloadReceipt {
        try await transfers.download(
            DownloadRequest(scope: .account(account), download: download, options: SendOptions(trace: .random())),
            into: DownloadTarget(destination: URL(filePath: "/downloads/fabric-transfer-test.bin")), progress: AccountTransfersTests.progress)
    }
}

/// One scripted answer of the transfer engine.
private enum ScriptedTransfer: Sendable {
    /// Refused with the restriction.
    case refuse(AccountRestriction)
    /// Refused `403 M_RESOURCE_LIMIT_EXCEEDED` with the limit.
    case limit(ResourceLimit)
    /// Answered.
    case answer
}

/// A transfer engine that answers each transfer with the next scripted answer, and refuses with a lock once the script
/// runs out, so a transfer the test did not script never proves a lift.
private final class ScriptedTransfers: TransferSender, Sendable {
    /// The answers still to give.
    private let answers = Mutex<[ScriptedTransfer]>([])

    /// Replaces the script.
    func script(_ script: [ScriptedTransfer]) {
        answers.withLock { $0 = script }
    }

    /// The next answer as an upload receipt for the request's media ID.
    func upload(_ request: UploadRequest, progress: TransferID) async throws(NetworkFailure) -> UploadReceipt {
        try next()
        guard case .toCreated(let endpoint) = request.operation, let uri = try? MxcUri("mxc://\(endpoint.serverName.rawValue)/\(endpoint.mediaId)") else {
            throw .cancelled
        }
        return UploadReceipt(uri: uri, serverDate: .unknown(.notReportedByServer))
    }

    /// The next answer as a five-byte file.
    func download(_ request: DownloadRequest, into target: DownloadTarget, progress: TransferID) async throws(NetworkFailure) -> DownloadReceipt {
        try next()
        return DownloadReceipt(file: target.destination, byteCount: 5, contentType: .none, serverDate: .unknown(.notReportedByServer))
    }

    /// Takes the next answer: returns for an answer, throws the restriction's or the limit's refusal.
    private func next() throws(NetworkFailure) {
        let answer = answers.withLock { $0.isEmpty ? ScriptedTransfer.refuse(.locked) : $0.removeFirst() }
        switch answer {
        case .answer:
            return
        case .refuse(let restriction):
            throw .authentication(.accountRestricted(restriction, reason: nil))
        case .limit(let limit):
            throw .rejected(.resourceLimitExceeded(limit), status: 403)
        }
    }
}
