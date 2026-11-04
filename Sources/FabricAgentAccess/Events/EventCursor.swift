package import FabricCore
package import FabricJSON
internal import FabricMCP
package import FabricSync
internal import Foundation

/// Where one account's events were read up to (agent access 4.8, 8.5): the journal epoch the position belongs to and
/// the last sequence read. A position in a journal that was not written yet holds no epoch.
package struct EventPosition: Sendable, Hashable, TokenState {
    /// The journal epoch, `nil` while the account's journal was not written.
    package let epoch: ArrivalEpoch?
    /// The last sequence read.
    package let seq: Int64

    /// A position.
    package init(epoch: ArrivalEpoch?, seq: Int64) {
        self.epoch = epoch
        self.seq = seq
    }

    /// Decodes `{epoch?, seq}`.
    package init(json: JSONView) throws(JSONDecodingError) {
        let text = try json.decodeIfPresent(String.self, at: "epoch")
        if let text {
            guard let bytes = try? Base64URL.decode(text) else {
                throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "agentAccess.eventCursor.epoch")))
            }
            epoch = ArrivalEpoch(bytes: Array(bytes))
        } else {
            epoch = nil
        }
        seq = try json.decode(Int64.self, at: "seq")
    }

    /// Encodes `{epoch?, seq}`.
    package func jsonValue() -> JSONValue {
        var object: JSONObject = ["seq": .number(JSONNumber(seq))]
        if let epoch {
            object["epoch"] = .string(Base64URL.encode(Data(epoch.bytes)))
        }
        return .object(object)
    }
}

/// Where a wait starts reading one account's journal (agent access 8.5).
package enum EventStart: Sendable, Hashable {
    /// After this sequence.
    case after(Int64)
    /// After this sequence, the cursor's position being older than the oldest row kept: `skipped` events were lost.
    case skipped(after: Int64, skipped: Int64)
}

/// An event cursor (agent access 4.8): `e1.` and one sealed part per account of the filter, each bound to the client,
/// the account, `events` and the store identity, holding the account's journal epoch and position. It lasts until the
/// account's journal epoch changes (`cursor_expired`); a part of another client, account or store, or a tampered one,
/// is `cursor_invalid`.
package enum EventCursor {
    /// The separator between the parts, outside base64url's alphabet.
    private static let separator: Character = "~"

    /// The cursor text of `positions`, each sealed with its account's tokens, in account order.
    package static func seal(_ positions: [AccountKey: EventPosition], tokens: [AccountKey: AccessTokens]) throws(ToolError) -> String {
        var parts: [String] = []
        for account in positions.keys.sorted(by: { $0.rawValue < $1.rawValue }) {
            guard let position = positions[account], let accountTokens = tokens[account] else {
                continue
            }
            let sealed = try accountTokens.seal(position, for: .eventCursor).text
            parts.append(String(sealed.dropFirst(TokenPrefix.eventCursor.rawValue.count)))
        }
        return TokenPrefix.eventCursor.rawValue + parts.joined(separator: String(separator))
    }

    /// The positions `text` holds for the accounts of `tokens`: each part must open under exactly one of them. An
    /// account of the filter the cursor holds no part for is absent from the answer (the wait starts it from now).
    package static func open(_ text: String, tokens: [AccountKey: AccessTokens]) throws(ToolError) -> [AccountKey: EventPosition] {
        let prefix = TokenPrefix.eventCursor.rawValue
        guard text.hasPrefix(prefix) else {
            throw .cursorInvalid
        }
        var positions: [AccountKey: EventPosition] = [:]
        for part in text.dropFirst(prefix.count).split(separator: separator, omittingEmptySubsequences: false) {
            let sealed = prefix + part
            let opened = tokens.compactMap { entry -> (AccountKey, EventPosition)? in
                guard let position = try? entry.value.open(sealed, as: EventPosition.self, for: .eventCursor) else {
                    return nil
                }
                return (entry.key, position)
            }
            guard opened.count == 1, let (account, position) = opened.first, positions[account] == nil else {
                throw .cursorInvalid
            }
            positions[account] = position
        }
        return positions
    }

    /// Where reading resumes from `position` in a journal now in `state` (8.5): its own epoch continues after its
    /// sequence, or from the oldest row kept with the difference reported when rows it had not read were pruned; a
    /// position of another epoch is `cursor_expired`. A position from before the journal was written starts the new
    /// journal from its first row, counting the rows pruned since.
    package static func start(from position: EventPosition, in state: ArrivalJournalState) throws(ToolError) -> EventStart {
        switch (position.epoch, state) {
        case (.none, .notWritten):
            return .after(position.seq)
        case (.some, .notWritten):
            throw .cursorExpired
        case (.none, .open(_, let oldest)):
            return resume(after: 0, oldest: oldest)
        case (.some(let epoch), .open(let current, let oldest)):
            guard epoch == current else {
                throw .cursorExpired
            }
            return resume(after: position.seq, oldest: oldest)
        }
    }

    /// Reading after `seq` in a journal whose oldest kept row is `oldest`: rows between were pruned, and are counted.
    private static func resume(after seq: Int64, oldest: Int64) -> EventStart {
        let lastPruned = oldest &- 1
        guard seq < lastPruned else {
            return .after(seq)
        }
        return .skipped(after: lastPruned, skipped: lastPruned &- seq)
    }
}
