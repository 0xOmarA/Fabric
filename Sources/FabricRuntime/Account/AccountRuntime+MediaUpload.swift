package import FabricAPI
package import FabricCore
internal import FabricE2EE

extension AccountRuntime {
    /// Uploads one file the user picked to the account's media repository through this lease (ES 1.3.8), for an
    /// interactive operation that needs only its content URI (a pack image the pack editor adds, W14.10): `POST
    /// /_matrix/media/v1/create` reserves the media ID and `PUT /upload/{server}/{mediaId}` sends the bytes, or `POST
    /// /upload` on a server that does not recognise `create`; the same endpoints and the same account transfers
    /// (restriction and limit reporting) as a message's attachment.
    ///
    /// It is not an intent: an upload that does not finish (the app quits, the network drops) leaves nothing to resume,
    /// and the operation that asked for it records nothing, so the user starts again. Uploads change the server's state,
    /// so only the owner sends them (backbone 3.4); a process that does not own the account has no lease to call this on.
    ///
    /// ```swift
    /// let uri = try await runtime.uploadMedia(StagedFile(url: picked, byteCount: size, contentType: "image/png"), owner: "pack-image")
    /// ```
    package nonisolated func uploadMedia(_ file: StagedFile, owner: String) async throws(NetworkFailure) -> MxcUri {
        let trace = TraceID.random()
        let operation: UploadOperation
        do {
            let created = try await context.sender.send(CreateContent(), scope: context.own.scope, options: SendOptions(trace: trace)).value.contentUri
            operation = .toCreated(UploadContentToMXC(serverName: created.server, mediaId: created.mediaId, file: file))
        } catch .rejected(.unrecognized, status: _) {
            operation = .direct(UploadContent(file: file))
        }
        let request = UploadRequest(scope: context.own.scope, operation: operation, options: SendOptions(trace: trace))
        return try await context.transfers.upload(request, progress: TransferID(owner: owner, part: .original)).uri
    }
}
