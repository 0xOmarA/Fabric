package import FabricAPI

/// The transfer sender every component of one account uses: the process's transfer engine, with each authenticated
/// upload's and download's outcome reported to the account's `AccountRestrictionWatch`, as `AccountSender` reports
/// every other request (CR-W0-17, CR-W0-18).
///
/// An attachment's upload is a step of the room send: a suspended account's upload refused with `M_USER_SUSPENDED`
/// parks the send `accountRestricted` like a refused `/send`, so the refusal has to mark the account restricted, and a
/// later upload the server answers (the owner's probe of that send, or the user's Try Again) has to prove the
/// suspension lifted, or the account's other parked work would wait for the hourly probe. A download the account's
/// token authenticates proves a lock lifted when it is answered, as any other authenticated request does. An upload
/// refused with `M_RESOURCE_LIMIT_EXCEEDED` is reported to the account's `ResourceLimitWatch` as `AccountSender`
/// reports a refused `/send`, and an answered upload, which changes the server's state, proves the limit lifted
/// (CR-W6-16).
///
/// ```swift
/// let transfers = AccountTransfers(base: environment.network.transfers, restrictions: watch, limits: limits)
/// ```
package struct AccountTransfers: TransferSender {
    /// The process's transfer engine.
    private let base: any TransferSender
    /// Where the account's restriction is learned.
    private let restrictions: AccountRestrictionWatch
    /// Where the account's resource limit is learned.
    private let limits: ResourceLimitWatch

    /// A transfer sender over `base`, reporting outcomes to `restrictions` and `limits`.
    package init(base: any TransferSender, restrictions: AccountRestrictionWatch, limits: ResourceLimitWatch) {
        self.base = base
        self.restrictions = restrictions
        self.limits = limits
    }

    /// Uploads, then reports the refusal or the answer under the upload endpoint's kind.
    package func upload(_ request: UploadRequest, progress: TransferID) async throws(NetworkFailure) -> UploadReceipt {
        let kind = Self.kind(of: request.operation)
        let order = restrictions.begin()
        let limitOrder = limits.begin()
        let receipt: UploadReceipt
        do {
            receipt = try await base.upload(request, progress: progress)
        } catch {
            refused(error, kind)
            limited(error, kind, scope: request.scope)
            throw error
        }
        answered(kind, scope: request.scope, began: order)
        if case .account = request.scope {
            limits.answered(kind, effect: .changesState, began: limitOrder)
        }
        return receipt
    }

    /// Downloads, then reports the refusal or, for a download the account's token authenticates, the answer.
    package func download(_ request: DownloadRequest, into target: DownloadTarget, progress: TransferID) async throws(NetworkFailure)
        -> DownloadReceipt
    {
        let kind = AccountRequestKind(of: request.download)
        let order = restrictions.begin()
        let receipt: DownloadReceipt
        do {
            receipt = try await base.download(request, into: target, progress: progress)
        } catch {
            refused(error, kind)
            throw error
        }
        if case .accessToken = request.download.auth {
            answered(kind, scope: request.scope, began: order)
        }
        return receipt
    }

    /// The engine's standing of the upload under `transfer`.
    package func bodyStanding(of transfer: TransferID) -> UploadBodyStanding {
        base.bodyStanding(of: transfer)
    }

    /// The kind of the endpoint an upload instantiates; both upload endpoints carry the access token.
    private static func kind(of operation: UploadOperation) -> AccountRequestKind {
        switch operation {
        case .toCreated(let endpoint): AccountRequestKind(of: endpoint)
        case .direct(let endpoint): AccountRequestKind(of: endpoint)
        }
    }

    /// Reports a refusal with an account restriction.
    private func refused(_ failure: NetworkFailure, _ kind: AccountRequestKind) {
        if case .authentication(.accountRestricted(let restriction, let reason)) = failure {
            restrictions.refused(restriction, reason: reason, kind: kind)
        }
    }

    /// Reports an upload of the account refused with a resource limit.
    private func limited(_ failure: NetworkFailure, _ kind: AccountRequestKind, scope: RequestScope) {
        guard case .account = scope, case .rejected(.resourceLimitExceeded(let limit), _) = failure else {
            return
        }
        limits.refused(limit, kind: kind, request: .other)
    }

    /// Reports an answered transfer of the account, begun at `order`.
    private func answered(_ kind: AccountRequestKind, scope: RequestScope, began order: RequestOrder) {
        guard case .account = scope else {
            return
        }
        restrictions.answered(kind, began: order)
    }
}
