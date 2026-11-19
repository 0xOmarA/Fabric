package import FabricCore
package import FabricStore
package import FabricWork

/// The notification responses that did not go out (DC 5.6, PN 1.7.3, 1.8.7): intents imported from a command
/// with `CommandOrigin.notificationResponse` that parked or failed on a room's, a call's or a verification lane.
///
/// Every visible change of such an intent marks `outgoing` at its room (the engine's writes of a room lane, and
/// the send pipeline's phase writes), so PN's ledger re-reads this list in the transaction that marked it and
/// raises one `responseNotSent` alert per entry, withdrawn once the intent succeeds or is cancelled (W8.5). The
/// list is derived from committed rows only.
///
/// ```swift
/// for unsent in try UnsentResponses.read(in: snapshot) { ... unsent.notification, unsent.room, unsent.reason ... }
/// ```
package enum UnsentResponses {
    /// Every parked or failed notification response on a room, call or verification lane.
    package static func read(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> [UnsentResponse] {
        var unsent: [UnsentResponse] = []
        for bytes in try snapshot.query(StuckIntentQuery.parkedOrFailed, NoBindings()) {
            guard let id = try? IntentID(bytes: bytes), case .found(let header) = try IntentRecords.header(of: id, in: snapshot),
                case .serial(let text, _) = header.lane, let key = try? LaneKey(encoded: text),
                case .found(.command(.notificationResponse(let notification))) = try IntentRecords.source(of: id, in: snapshot)
            else {
                continue
            }
            let room: RoomId
            switch key {
            case .room(let id), .call(let id, _), .verification(let id): room = id
            case .sharedDocument, .accountSecurity, .profile, .deviceRenames, .administration, .identityGate, .signatureUploads: continue
            }
            switch (header.parkReason, header.terminalReason) {
            case (.known(let reason), _): unsent.append(UnsentResponse(intent: id, room: room, notification: notification, reason: .parked(reason)))
            case (_, .known(let reason)): unsent.append(UnsentResponse(intent: id, room: room, notification: notification, reason: .failed(reason)))
            default: continue
            }
        }
        return unsent
    }
}

/// One notification response that did not go out.
package struct UnsentResponse: Sendable, Equatable {
    /// The intent.
    package let intent: IntentID
    /// The room it was for.
    package let room: RoomId
    /// The notification the user answered.
    package let notification: NotificationIdentifier
    /// Why it stopped.
    package let reason: UnsentReason
}

/// Why a notification response stopped.
package enum UnsentReason: Sendable, Equatable {
    /// It waits for the user or for repair.
    case parked(ParkReason)
    /// It failed for good.
    case failed(TerminalReason)
}

/// Parked and failed intents.
enum StuckIntentQuery: StoreQuery {
    /// States 3 and 5.
    case parkedOrFailed

    /// No parameters.
    typealias Bindings = NoBindings
    /// The intent ID bytes.
    typealias Row = [UInt8]

    /// The SQL.
    var sql: StaticString { "SELECT intent_id FROM intent WHERE state IN (3, 5)" }
    /// `work`.
    var module: SchemaModuleID { WorkModule.id }
}
