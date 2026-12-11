package import FabricJSON
package import FabricStore
package import FabricWork

/// A local inbox operation on captured occurrence IDs. Clearing cannot affect membership or transmit a receipt.
package enum ActivityDisposition: String, Sendable {
    case read
    case unread
    case clear
    case restore
}

package struct ActivityAttentionCommand: CommandPayload {
    package static let kind = CommandKindID("notify.activityAttention")
    package static let payloadVersions = DeclaredPayloadVersions.firstOnly

    package let disposition: ActivityDisposition
    package let ids: Set<String>

    package init(_ disposition: ActivityDisposition, ids: Set<String>) {
        self.disposition = disposition
        self.ids = ids
    }

    package init(json: JSONView) throws(JSONDecodingError) {
        guard let disposition = ActivityDisposition(rawValue: try json.decode(String.self, at: "disposition")) else {
            throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "notify.activityAttention.disposition")))
        }
        let values = try json.member("occurrences").elements()
        guard values.count <= 50_000 else {
            throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "notify.activityAttention.occurrences")))
        }
        self.disposition = disposition
        self.ids = Set(try values.map { value throws(JSONDecodingError) in try value.string() })
    }

    package func jsonValue() -> JSONValue {
        ["disposition": .string(disposition.rawValue), "occurrences": .array(ids.sorted().map(JSONValue.string))]
    }
}

package struct ActivityAttentionHandler: CommandHandler {
    package init() {}

    package func handle(_ command: ImportedCommand<ActivityAttentionCommand>, in txn: inout WriteTransaction) throws(StoreFailure) {
        try Self.apply(command.payload, in: &txn)
    }

    static func apply(_ payload: ActivityAttentionCommand, in txn: inout WriteTransaction) throws(StoreFailure) {
        let ids = String(decoding: JSONValue.array(payload.ids.sorted().map(JSONValue.string)).encoded(), as: UTF8.self)
        try txn.execute(ActivityAttentionWrite(payload.disposition), ids, effect: .changes([.activityInbox: [.account]]))
    }
}

private struct ActivityAttentionWrite: StoreStatement {
    typealias Bindings = String
    let action: ActivityDisposition

    init(_ action: ActivityDisposition) {
        self.action = action
    }

    var module: SchemaModuleID { .notify }
    var sql: StaticString {
        switch action {
        case .read:
            """
            INSERT INTO activity_attention (occurrence_id, manual_read)
            SELECT a.occurrence_id, 1 FROM json_each(?1) AS requested
            JOIN activity_visible AS a ON a.occurrence_id = requested.value WHERE a.cleared = 0
            ON CONFLICT (occurrence_id) DO UPDATE SET manual_read = 1, read_baseline = NULL WHERE cleared = 0
            """
        case .unread:
            """
            INSERT INTO activity_attention (occurrence_id, manual_read, read_baseline)
            SELECT a.occurrence_id, 0, o.receipt_key FROM json_each(?1) AS requested
            JOIN activity_visible AS a ON a.occurrence_id = requested.value
            JOIN activity_occurrence AS o ON o.occurrence_id = a.occurrence_id WHERE a.cleared = 0 AND o.reaction IS NULL
            ON CONFLICT (occurrence_id) DO UPDATE SET manual_read = 0, read_baseline = excluded.read_baseline WHERE cleared = 0
            """
        case .clear:
            """
            INSERT INTO activity_attention (occurrence_id, cleared, manual_read)
            SELECT a.occurrence_id, 1, 1 FROM json_each(?1) AS requested
            JOIN activity_visible AS a ON a.occurrence_id = requested.value WHERE a.cleared = 0
            ON CONFLICT (occurrence_id) DO UPDATE SET cleared = 1, manual_read = 1, read_baseline = NULL
            """
        case .restore:
            """
            UPDATE activity_attention SET cleared = 0, manual_read = 1, read_baseline = NULL
            WHERE cleared = 1 AND occurrence_id IN (
              SELECT a.occurrence_id FROM json_each(?1) AS requested JOIN activity_visible AS a ON a.occurrence_id = requested.value
            )
            """
        }
    }
}
