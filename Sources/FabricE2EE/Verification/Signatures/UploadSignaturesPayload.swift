internal import FabricCore
package import FabricJSON
package import FabricWork

/// The persisted state of one `e2ee.uploadSignatures` intent: the flow it reports to, the signatures it
/// uploads, the signed bytes once built (so every retry, by either process, sends the same bytes) and how many
/// times a read-back missed them.
package struct UploadSignaturesPayload: IntentPayload {
    /// The flow that waits for the confirmation.
    package let flow: FlowID
    /// The signatures to upload.
    package let targets: [SignatureTarget]
    /// The signed upload, once built.
    package let stage: SignatureStage
    /// Read-backs that did not find the signatures so far.
    package let misses: Int

    /// A payload from its parts.
    package init(flow: FlowID, targets: [SignatureTarget], stage: SignatureStage, misses: Int) {
        self.flow = flow
        self.targets = targets
        self.stage = stage
        self.misses = misses
    }

    /// Decodes `{"flow", "targets", "stage", "misses"}`.
    package init(json: JSONView) throws(JSONDecodingError) {
        flow = try json.decode(FlowID.self, at: "flow")
        targets = try json.decode([String].self, at: "targets").map { name throws(JSONDecodingError) in
            guard let target = SignatureTarget(name: name) else {
                throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "e2ee.uploadSignatures.target")))
            }
            return target
        }
        let stageView = try json.member("stage")
        if case .string = stageView.kind {
            stage = .planned
        } else {
            stage = .signed(
                SignedUpload(
                    body: try stageView.member("body").value(),
                    expected: try (try stageView.member("expected")).elements().map { view throws(JSONDecodingError) in
                        guard let target = SignatureTarget(name: try view.decode(String.self, at: "target")) else {
                            throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "e2ee.uploadSignatures.target")))
                        }
                        return ExpectedSignature(
                            user: try view.decode(UserId.self, at: "user"), keyName: try view.decode(String.self, at: "key"),
                            signer: try view.decode(String.self, at: "signer"), target: target)
                    }))
        }
        misses = Int(try json.decode(Int64.self, at: "misses"))
    }

    /// Encodes the JSON form.
    package func jsonValue() -> JSONValue {
        let stageValue: JSONValue =
            switch stage {
            case .planned:
                "planned"
            case .signed(let upload):
                [
                    "body": upload.body,
                    "expected": .array(
                        upload.expected.map {
                            ["user": $0.user.jsonValue(), "key": .string($0.keyName), "signer": .string($0.signer), "target": .string($0.target.name)]
                        }),
                ]
            }
        return [
            "flow": flow.jsonValue(), "targets": .array(targets.map { .string($0.name) }), "stage": stageValue,
            "misses": .number(JSONNumber(Int64(misses))),
        ]
    }
}

/// Whether the signatures are built.
package enum SignatureStage: Sendable, Equatable {
    /// Not built yet.
    case planned
    /// Built: the bytes every attempt sends.
    case signed(SignedUpload)
}

/// The steps of `e2ee.uploadSignatures`.
package enum UploadSignaturesStep: String, IntentStep {
    /// Local: sign the fixed keys with the held private keys.
    case sign
    /// Remote: `POST /keys/signatures/upload` with the committed bytes.
    case upload
    /// Remote: `POST /keys/query`, the read-back that must show every signature (E6).
    case confirm
}
