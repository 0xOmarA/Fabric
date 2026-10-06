internal import FabricCore
internal import FabricE2EE
internal import FabricJSON
internal import FabricStore
internal import FabricWork

// The payload member encodings the send pipeline's intent payloads share: commit counters, watermarks, intent
// IDs, share rechecks and durations, each refusing a stored value it cannot represent instead of defaulting.

/// Commit counters as payload members.
enum SendCommits {
    /// The counter at `key`.
    static func decode(_ json: JSONView, at key: JSONKey) throws(JSONDecodingError) -> CommitSeq {
        let raw = try json.decode(Int64.self, at: key)
        do {
            return try CommitSeq(raw)
        } catch {
            throw SendText.violation("sync.send.commit")
        }
    }

    /// The counter as JSON.
    static func json(_ commit: CommitSeq) -> JSONValue {
        .number(JSONNumber(commit.value))
    }
}

/// Watermarks as payload members.
enum SendWatermark {
    /// Decodes a stored watermark.
    static func decode(_ view: JSONView) throws(JSONDecodingError) -> CustodyWatermark {
        guard let value = UInt64(exactly: try view.int64()) else {
            throw SendText.violation("sync.send.watermark")
        }
        return CustodyWatermark(value)
    }

    /// The watermark as JSON.
    static func json(_ watermark: CustodyWatermark) -> JSONValue {
        .number(JSONNumber(Int64(clamping: watermark.value)))
    }
}

/// Intent IDs as payload members: 32 lowercase hex digits, as `IntentID.description` writes them.
enum SendIntentText {
    /// Decodes a hex intent ID.
    static func decode(_ view: JSONView) throws(JSONDecodingError) -> IntentID {
        let digits = Array(try view.string().utf8)
        guard digits.count == 32 else {
            throw SendText.violation("sync.send.intentID")
        }
        let bytes = stride(from: 0, to: 32, by: 2).compactMap { offset in
            UInt8(String(decoding: digits[offset..<offset + 2], as: UTF8.self), radix: 16)
        }
        do {
            return try IntentID(bytes: bytes)
        } catch {
            throw SendText.violation("sync.send.intentID")
        }
    }

    /// The hex form of `id`.
    static func json(_ id: IntentID) -> JSONValue {
        .string(id.description)
    }
}

/// `ShareRecheck` as a payload member.
enum ShareRecheckText {
    /// Decodes `{"after": ms}` or `{"after": null}`.
    static func decode(_ view: JSONView) throws(JSONDecodingError) -> ShareRecheck {
        guard let milliseconds = try SendText.nullable(Int64.self, at: "after", of: view) else {
            return .onStoreChange
        }
        return .onStoreChangeOrAfter(.milliseconds(milliseconds))
    }

    /// Encodes the recheck.
    static func json(_ recheck: ShareRecheck) -> JSONValue {
        switch recheck {
        case .onStoreChange: ["after": .null]
        case .onStoreChangeOrAfter(let duration): ["after": .number(JSONNumber(SendDurations.milliseconds(duration)))]
        }
    }
}

/// Duration arithmetic that never traps.
enum SendDurations {
    /// Whole milliseconds of `duration`, clamped to `Int64`.
    static func milliseconds(_ duration: Duration) -> Int64 {
        let parts = duration.components
        let (scaled, overflow) = parts.seconds.multipliedReportingOverflow(by: 1_000)
        guard !overflow else {
            return parts.seconds < 0 ? .min : .max
        }
        let (total, carried) = scaled.addingReportingOverflow(parts.attoseconds / 1_000_000_000_000_000)
        return carried ? .max : total
    }
}
