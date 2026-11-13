import FabricAccount
import FabricE2EE
import FabricNotify
import FabricSync
import FabricWork

/// The intent kinds the account runtime registers one by one (DC, EI and the identity gate); the send pipeline and
/// the account operations add theirs on top.
enum RuntimeKinds {
    /// Their identifiers.
    static let expected: Set<IntentKindID> = [
        RepairRoomKind.id, RefreshRoomStateKind.id, ResolveSendersKind.id, PublishMarkerKind.id, PublishTypingKind.id,
        PublishPresenceKind.id, NotificationGapFillKind.id, UnignoreRefetchKind.id, UnignoreMembershipKind.id,
        SharedDocumentEditKind<UserDocuments>.id, SharedDocumentEditKind<IdentityDocuments>.id, UploadKeysKind.id, QueryKeysKind.id,
        ClaimKeysKind.id, SendToDeviceKind.id, RequestKeyKind.id, RepairChannelKind.id, CompleteSharesKind.id, UploadSignaturesKind.id,
        ReadBackupVersionKind.id, BackupFetchKind.id, ShareHistoryKind.id, IdentityOperationsKind.id, ConfirmIdentityKind.id,
    ]
}
