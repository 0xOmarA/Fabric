internal import FabricAPI
internal import FabricCore
internal import FabricE2EE
internal import FabricWork

/// The content-repository requests every upload of the send pipeline makes (DC 12.5; `content-repo.yaml`): a media
/// ID from `POST /_matrix/media/v1/create`, then one staged file to it with a known `Content-Length`. A message's
/// attachment (`sync.sendRoomEvent`) and a room photo (`sync.setRoomPhoto`) share it, so the `M_UNRECOGNIZED` fallback to
/// `POST /upload` (ES 1.3.8), the limit refusals kept as the item's failure (CR-W6-16) and the expired media IDs
/// (R181) are handled once.
///
/// A media ID the server let expire is reported as `expired`, not as a refusal: the server's `unused_expires_at` passed
/// on the homeserver's clock before the upload (nothing is sent to the dead ID), or the `PUT` answered `404 M_NOT_FOUND`
/// (`uploadContentToMXC`: "The MXC ID has expired"). The caller's recording then reserves a new ID once
/// (`FileUpload.afterExpiry(retried:)`). A part that goes up with `POST /upload` has no ID to expire, so its 404 stays
/// the failure it is.
///
/// ```swift
/// switch try await MediaTransfer(context: context).upload(file, mode: .plaintext, progress: id, trace: trace) {
/// case .uploaded(let uri): record(uri)
/// case .expired: reserveAgain()
/// case .tooLarge: blockAsTooLarge()
/// case .refused(let failure): keep(failure)
/// }
/// ```
struct MediaTransfer {
    /// The send pipeline's dependencies: the coordinator, its transfers, the staging folder, the temporary plaintext
    /// root and the homeserver's clock.
    let context: SendContext

    /// `POST /_matrix/media/v1/create`: a media ID reserved for the next file, with its expiry. A server that does not
    /// recognise `create` (`M_UNRECOGNIZED`, or 404/405 without a Matrix body) gets `POST /upload` instead (ES 1.3.8).
    func create(trace: TraceID) async throws(RemoteFailure) -> MediaCreation {
        do {
            let received = try await context.sender.send(CreateContent(), scope: context.device.scope, options: SendOptions(trace: trace))
            return .created(ReservedMedia(uri: received.value.contentUri, expiry: MediaIdExpiry(unusedExpiresAt: received.value.unusedExpiresAt)))
        } catch .rejected(.unrecognized, status: _) {
            return .unrecognized
        } catch {
            guard let failure = SendFailure(limitOf: error) else {
                throw RemoteFailure(error)
            }
            return .refused(failure)
        }
    }

    /// One staged file: `PUT /_matrix/media/v3/upload/{server}/{mediaId}` to its reserved media ID, or `POST
    /// /_matrix/media/v3/upload` when the server does not recognise `create`; the ciphertext as-is, or its decryption in
    /// a 0600 temporary file deleted when this call returns (DC 12.5). A reserved ID whose `unused_expires_at` passed is
    /// `expired` before any byte is decrypted or sent.
    func upload(_ upload: FileUpload, mode: UploadMode, progress: TransferID, trace: TraceID) async throws(RemoteFailure) -> MediaPartAnswer {
        let target: UploadTarget
        switch upload.state {
        case .created(let reserved):
            guard !reserved.hasExpired(at: context.homeserverClock.now()) else {
                return .expired
            }
            target = .reserved(reserved.uri)
        case .direct:
            target = .direct
        case .pending, .uploaded:
            throw .classified(.localFault)
        }
        let staged = upload.staged
        let plaintext: PlaintextUpload?
        let file: StagedFile
        switch mode {
        case .ciphertext:
            plaintext = nil
            file = staged.stagedFile(in: context.staging)
        case .plaintext:
            let decrypted = try PlaintextUpload.decrypt(staged, from: context.staging, into: context.temporary, census: context.census)
            plaintext = decrypted
            file = decrypted.file
        case .undecided:
            throw .classified(.localFault)
        }
        defer { plaintext?.remove() }
        let operation: UploadOperation =
            switch target {
            case .reserved(let uri): .toCreated(UploadContentToMXC(serverName: uri.server, mediaId: uri.mediaId, file: file))
            case .direct: .direct(UploadContent(file: file))
            }
        let request = UploadRequest(scope: context.device.scope, operation: operation, options: SendOptions(trace: trace))
        do {
            return .uploaded(try await context.transfers.upload(request, progress: progress).uri)
        } catch .rejected(.notFound, status: 404) where target.expires {
            return .expired
        } catch .rejected(.tooLarge, status: _) {
            return .tooLarge
        } catch {
            guard let failure = SendFailure(limitOf: error) else {
                throw RemoteFailure(error)
            }
            return .refused(failure)
        }
    }
}

/// What `POST /media/v1/create` came to.
enum MediaCreation: Sendable {
    /// A media ID reserved, with its expiry.
    case created(ReservedMedia)
    /// The server does not recognise `create`: the files go up with `POST /upload`.
    case unrecognized
    /// The server refused it for a limit, which the item's failure keeps.
    case refused(SendFailure)
}

/// What one file's upload came to.
enum MediaPartAnswer: Sendable {
    /// The file lives at this URI.
    case uploaded(MxcUri)
    /// Its reserved media ID expired: the file needs a new one.
    case expired
    /// The server, or a proxy in front of it, refused the file as too large (`413`, `M_TOO_LARGE` or no Matrix body):
    /// sending it again cannot help.
    case tooLarge
    /// The server refused it for a limit, which the item's failure keeps.
    case refused(SendFailure)
}

/// Where one file's bytes go.
private enum UploadTarget {
    /// The media ID `create` reserved.
    case reserved(MxcUri)
    /// `POST /upload`, the server allocating the ID.
    case direct

    /// Whether the server can have let the target expire.
    var expires: Bool {
        switch self {
        case .reserved: true
        case .direct: false
        }
    }
}
