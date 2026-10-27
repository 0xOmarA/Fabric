internal import FabricCore
package import FabricJSON
package import FabricWork

/// The persisted state of one `e2ee.uploadSignatures` intent: what it signs (a verification flow's signatures, or one
/// verified pin held without a signature, EI 1.12), the signed bytes once built (so every retry, by either process,
/// sends the same bytes) and how many times a read-back missed them.
///
/// Payload version 2 adds the held-pin form; version 1 rows (flows only) decode unchanged:
/// `{"flow", "targets", "stage", "misses"}` or `{"pin": {"user", "master", "signer"}, "stage", "misses"}`.
package struct UploadSignaturesPayload: IntentPayload {
    /// What the intent signs.
    package let subject: SignatureSubject
    /// The signed upload, once built.
    package let stage: SignatureStage
    /// Read-backs that did not find the signatures so far.
    package let misses: Int

    /// A payload from its parts.
    package init(subject: SignatureSubject, stage: SignatureStage, misses: Int) {
        self.subject = subject
        self.stage = stage
        self.misses = misses
    }

    /// A flow's payload from its parts.
    package init(flow: FlowID, targets: [SignatureTarget], stage: SignatureStage, misses: Int) {
        self.init(subject: .flow(flow, targets), stage: stage, misses: misses)
    }

    /// The same intent at `stage` with `misses`.
    func with(stage: SignatureStage, misses: Int) -> UploadSignaturesPayload {
        UploadSignaturesPayload(subject: subject, stage: stage, misses: misses)
    }

    /// Decodes either form.
    package init(json: JSONView) throws(JSONDecodingError) {
        if let pin = json["pin"] {
            subject = .heldPin(try HeldPin(json: pin))
        } else {
            let flow = try json.decode(FlowID.self, at: "flow")
            let targets = try json.decode([String].self, at: "targets").map { name throws(JSONDecodingError) in
                guard let target = SignatureTarget(name: name) else {
                    throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "e2ee.uploadSignatures.target")))
                }
                return target
            }
            subject = .flow(flow, targets)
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
        switch subject {
        case .flow(let flow, let targets):
            return [
                "flow": flow.jsonValue(), "targets": .array(targets.map { .string($0.name) }), "stage": stageValue,
                "misses": .number(JSONNumber(Int64(misses))),
            ]
        case .heldPin(let pin):
            return ["pin": pin.jsonValue, "stage": stageValue, "misses": .number(JSONNumber(Int64(misses)))]
        }
    }
}

/// What one `e2ee.uploadSignatures` intent signs.
package enum SignatureSubject: Sendable, Equatable {
    /// A verification flow's signatures, reported to the flow.
    case flow(FlowID, [SignatureTarget])
    /// One verified pin of another user, held without a signature (EI 1.12 `heldVerificationsSigned`); a refusal is
    /// recorded in `held_signature_refusal`.
    case heldPin(HeldPin)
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
