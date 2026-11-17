package import FabricCore
internal import FabricCrypto
package import FabricJSON
package import FabricStore
package import FabricWork

/// The persisted state of one `e2ee.uploadKeys` intent (EI 1.13, 1.34): what it is for and, once `generate`
/// ran, the exact body it uploads.
///
/// JSON form `{"stage": "planned", "purpose": p, "fallback": f, "refusals": n?}` or
/// `{"stage": "frozen", "purpose": p, "fallback": f, "refusals": n?, "batch": b64, "body": {...}, "w": n?}`. The frozen
/// body is what every retry sends, by either process (backbone 4.5): its keys carry IDs that were never used before, so
/// a server that already stored them skips them (T1) and a retry can only repeat identical bytes. `refusals` counts the
/// batches of this intent the server refused, which sets the pause before the next (absent means none; a build that
/// does not know the member reads the payload as before).
package struct UploadKeysPayload: IntentPayload {
    /// Why the upload exists.
    package let purpose: UploadPurpose
    /// Whether the body is frozen.
    package let stage: UploadStage
    /// How many batches of this intent the server refused (`UploadKeysKind.pause(afterRefusals:)`).
    package let refusals: Int

    /// A payload from its parts.
    package init(purpose: UploadPurpose, stage: UploadStage, refusals: Int = 0) {
        self.purpose = purpose
        self.stage = stage
        self.refusals = refusals
    }

    /// Decodes the JSON form.
    package init(json: JSONView) throws(JSONDecodingError) {
        purpose = try UploadPurpose(
            purpose: try json.decode(String.self, at: "purpose"), fallback: try json.decode(String.self, at: "fallback"))
        refusals =
            switch json["refusals"] {
            case .some: try json.decode(Int.self, at: "refusals")
            case .none: 0
            }
        guard refusals >= 0 else {
            throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "e2ee.uploadKeys.refusals")))
        }
        switch try json.decode(String.self, at: "stage") {
        case "planned":
            stage = .planned
        case "frozen":
            let batchText = try json.decode(String.self, at: "batch")
            guard let bytes = try? Base64.decode(batchText), let batch = try? IntentID(bytes: bytes) else {
                throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "e2ee.uploadKeys.batch")))
            }
            let output: OutputWatermark =
                switch json["w"] {
                case .some(let view): .committed(try CustodyWatermark(payload: view))
                case .none: .noOutboundOutput
                }
            stage = .frozen(FrozenUpload(batch: batch, body: try json.member("body").value(), output: output))
        default:
            throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "e2ee.uploadKeys.stage")))
        }
    }

    /// Encodes the JSON form.
    package func jsonValue() -> JSONValue {
        var object = JSONObject(members: [
            JSONObject.Member(key: "purpose", value: .string(purpose.purposeText)),
            JSONObject.Member(key: "fallback", value: .string(purpose.fallbackText)),
        ])
        if refusals > 0 {
            object["refusals"] = .number(JSONNumber(Int64(refusals)))
        }
        switch stage {
        case .planned:
            object["stage"] = "planned"
        case .frozen(let frozen):
            object["stage"] = "frozen"
            object["batch"] = .string(Base64.encode(frozen.batch.bytes))
            object["body"] = frozen.body
            if case .committed(let watermark) = frozen.output {
                object["w"] = watermark.json
            }
        }
        return .object(object)
    }

    /// The idempotency key of the one live upload: at most one batch exists at a time (EI 1.13).
    package static let key = IdempotencyKey(kind: UploadKeysKind.id, naturalText: "keys")
}

/// Why an upload exists.
package enum UploadPurpose: Sendable, Hashable {
    /// Bring the server's one-time keys back to 50, publish a fallback key when none is published or the
    /// rotation says so, and publish the device keys while they are unpublished.
    case replenish(FallbackRotation)
    /// The server omitted the count: ask for it with an empty upload, once per streak (EI 1.13).
    case confirmCount

    /// Decodes the two text members.
    init(purpose: String, fallback: String) throws(JSONDecodingError) {
        switch (purpose, fallback) {
        case ("replenish", "asNeeded"): self = .replenish(.asNeeded)
        case ("replenish", "rotate"): self = .replenish(.rotate)
        case ("confirm", _): self = .confirmCount
        default: throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "e2ee.uploadKeys.purpose")))
        }
    }

    /// The `purpose` member.
    var purposeText: String {
        switch self {
        case .replenish: "replenish"
        case .confirmCount: "confirm"
        }
    }

    /// The `fallback` member.
    var fallbackText: String {
        switch self {
        case .replenish(.asNeeded), .confirmCount: "asNeeded"
        case .replenish(.rotate): "rotate"
        }
    }
}

/// Whether a replenishing upload must carry a new fallback key although one is published.
package enum FallbackRotation: Sendable, Hashable {
    /// Only when no fallback key is published or on its way.
    case asNeeded
    /// The server reported the published fallback key used: publish a new one (EI 1.13).
    case rotate
}

/// Whether an upload's body is frozen.
package enum UploadStage: Sendable, Hashable {
    /// `generate` has not run.
    case planned
    /// The body every attempt sends.
    case frozen(FrozenUpload)
}

/// A frozen upload.
package struct FrozenUpload: Sendable, Hashable {
    /// The batch the generated keys belong to (`prekey.batch_id`).
    package let batch: IntentID
    /// The exact `POST /keys/upload` body.
    package let body: JSONValue
    /// The custody watermark the request waits for, when the body carries newly generated keys.
    package let output: OutputWatermark

    /// A frozen upload from its parts.
    package init(batch: IntentID, body: JSONValue, output: OutputWatermark) {
        self.batch = batch
        self.body = body
        self.output = output
    }
}

/// Whether a frozen request carries outbound crypto output that must be mirrored before it leaves (EI 1.7).
package enum OutputWatermark: Sendable, Hashable {
    /// It carries none (a confirmation, a re-upload of published device keys).
    case noOutboundOutput
    /// It carries output committed at this watermark.
    case committed(CustodyWatermark)
}

/// The steps of `e2ee.uploadKeys`.
package enum UploadKeysStep: String, IntentStep {
    /// Decides and generates the keys and freezes the body (local, freezing).
    case generate
    /// `POST /keys/upload` with the frozen body (remote).
    case upload
}
