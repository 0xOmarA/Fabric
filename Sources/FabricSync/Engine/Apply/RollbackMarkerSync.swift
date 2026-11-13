internal import FabricCore
internal import FabricE2EE
internal import FabricJSON
internal import FabricProtocol
internal import FabricStore
internal import FabricWork
internal import os

/// What sync does with the rollback markers' account data (EI 1.7, `RollbackMarkerDocument`).
///
/// `app.fabric.rollback_markers`: when this device's key is missing from the delivered copy while the identity gate is
/// confirmed from the server marker, another device's write dropped it, and the confirmation runs again to merge it
/// back (`IdentityGate.syncedMarkers`). An older build's `app.fabric.rollback_marker.<device_id>` with any content is
/// emptied to `{}` through an identity-document edit, keyed by the type so one delivered twice queues one edit.
enum RollbackMarkerSync {
    /// Handles one delivered global document of `type`; any other type is left alone.
    static func received(
        type: String, content: EventContentView, creator: IntentCreator, trace: TraceID, in txn: inout WriteTransaction
    ) throws(StoreFailure) {
        if type == RollbackMarkerDocument.type {
            guard let object = try? JSONObject(json: content.view) else {
                return
            }
            _ = try IdentityGate(creator: creator).syncedMarkers(object, in: &txn)
            return
        }
        guard let legacy = RollbackMarkerDocument.legacyDevice(ofType: type), let device = try? DeviceId(legacy) else {
            return
        }
        guard let object = try? JSONObject(json: content.view), !object.members.isEmpty else {
            return
        }
        try retire(device, type: type, creator: creator, trace: trace, in: &txn)
    }

    /// Queues the edit that empties `device`'s old marker, unless one for it is live.
    private static func retire(_ device: DeviceId, type: String, creator: IntentCreator, trace: TraceID, in txn: inout WriteTransaction)
        throws(StoreFailure)
    {
        guard let edit = try? KeyedDocumentEdit(.retiredRollbackMarker(device)) else {
            return
        }
        let id = IntentID.random()
        let kind = SharedDocumentEditKind<IdentityDocuments>.self
        let insertion = try creator.insert(
            NewIntent<SharedDocumentEditKind<IdentityDocuments>>(
                id: id, payload: SharedDocumentEditPayload(edit: edit, intent: id), key: IdempotencyKey(kind: kind.id, naturalText: type),
                source: .internalWork, dependencies: [], trace: trace),
            in: &txn)
        if case .inserted(let inserted) = insertion {
            try SharedDocumentPending.insert(edit, intent: inserted, in: &txn)
            Log.sync.notice("an older build's rollback marker is emptied")
        }
    }
}
