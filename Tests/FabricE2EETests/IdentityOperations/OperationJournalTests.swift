import FabricAPI
import FabricCore
import FabricCrypto
@testable import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricStore
import Testing

/// The identity operations' journal as data (EI 1.28, C67): the reset's thirteen steps and their resume points,
/// compensation built from every planned patch, and the persisted payload, material and step codes.
struct OperationJournalTests {
    /// The reset's program numbers its phases 1 to 13 without going back, and every write that resumes from a
    /// check resumes from an earlier check phase: steps 6 and 7 from step 5, step 9 from step 8.
    @Test func resetProgramWalksTheThirteenStepsInOrderWithEarlierCheckResumes() {
        // Arrange
        let program = OperationProgram.steps(for: .resetIdentity)

        // Act
        let numbers = program.map(\.number)
        let resumes = program.compactMap { step -> ResumeLink? in
            guard case .patches(_, .check(let target), _) = step.phase else {
                return nil
            }
            return ResumeLink(from: step.number, to: target)
        }
        let checkNumbers = Set(program.compactMap { step -> Int64? in
            guard case .check = step.phase else {
                return nil
            }
            return step.number
        })

        // Assert
        #expect(Set(numbers) == Set(1...13))
        #expect(numbers == numbers.sorted())
        #expect(resumes == [ResumeLink(from: 6, to: 5), ResumeLink(from: 7, to: 5), ResumeLink(from: 9, to: 8)])
        #expect(resumes.allSatisfy { checkNumbers.contains($0.to) && $0.to < $0.from })
        #expect(program.last?.phase == .finish)
    }

    /// Compensation undoes every patch the program planned, confirmed or not (a write whose response was lost may
    /// have landed), newest first and each once: the reset's unconditional switch by a compare-and-set back to
    /// the O it saw, then our entries (step 7 planned twice, with fresh ciphertexts, after going back to step 5),
    /// then our key description.
    @Test func compensationUndoesEveryPlannedPatchNewestFirstOnce() throws {
        // Arrange
        let new = try SecretStorageKeyId("N")
        let old = try SecretStorageKeyId("O")
        let description = JSONObject(members: [JSONObject.Member(key: "algorithm", value: "m.secret_storage.v1.aes-hmac-sha2")])
        let first = SecretEntryCopy(keyId: new, encrypted: JSONObject(members: [JSONObject.Member(key: "iv", value: "first")]))
        let second = SecretEntryCopy(keyId: new, encrypted: JSONObject(members: [JSONObject.Member(key: "iv", value: "second")]))
        var payload = IdentityOperationPayload(operation: try IntentID(bytes: Array(repeating: 3, count: 16)), kind: .resetIdentity)
        payload.facts.seenDefault = .key(old)
        payload.facts.planned = [
            .describeKey(new, description), .secret(.crossSigningMaster, .adding(first)), .secret(.crossSigningSelfSigning, .adding(first)),
            .secret(.crossSigningMaster, .adding(second)), .secret(.crossSigningSelfSigning, .adding(second)),
            .defaultKey(.unconditional(to: new)),
        ]

        // Act
        let steps = OperationFlow.compensation(of: payload)

        // Assert
        #expect(steps.map(\.number) == [1, 2, 3])
        #expect(steps.first?.patches == [.defaultKey(.compareAndSet(expected: .key(new), to: old))])
        #expect(
            steps.dropFirst().first?.patches == [
                .secret(.crossSigningSelfSigning, try SecretEntryChange(addition: nil, removals: [new])),
                .secret(.crossSigningMaster, try SecretEntryChange(addition: nil, removals: [new])),
            ])
        #expect(steps.last?.patches == [.clearKey(new, written: description)])
    }

    /// A reset stopped by step 5 before its first secret-storage phase was planned has nothing to compensate,
    /// so the check ends it at once; one that planned step 6 clears N's description even though no write of it
    /// was confirmed.
    @Test func compensationAtStepFiveCoversExactlyWhatWasPlanned() throws {
        // Arrange
        let new = try SecretStorageKeyId("N")
        let description = JSONObject(members: [JSONObject.Member(key: "algorithm", value: "m.secret_storage.v1.aes-hmac-sha2")])
        var untouched = IdentityOperationPayload(operation: try IntentID(bytes: Array(repeating: 4, count: 16)), kind: .resetIdentity)
        untouched.facts.seenDefault = .key(try SecretStorageKeyId("O"))
        var described = untouched
        described.facts.planned = [.describeKey(new, description)]

        // Act
        let none = OperationFlow.compensation(of: untouched)
        let clearing = OperationFlow.compensation(of: described)

        // Assert
        #expect(none == [])
        #expect(clearing == [CompensationStep(number: 3, patches: [.clearKey(new, written: description)])])
    }

    /// The payload survives its persisted form at every stage, with every fact recorded, including the
    /// difference between "not seen" and "seen: no default".
    @Test func payloadRoundTripsEveryStageAndFact() throws {
        // Arrange
        let id = try SecretStorageKeyId("N")
        let version = try BackupVersionID("7")
        let server = ServerBackupVersion(version: version, algorithm: "m.megolm_backup.v1.curve25519-aes-sha2", authData: JSONObject(), count: 3)
        var base = IdentityOperationPayload(operation: try IntentID(bytes: Array(repeating: 5, count: 16)), kind: .resetBackup(.acceptedLoss(keysAtRisk: 12)))
        base.facts.seenDefault = DefaultKeyName.none
        base.facts.target = id
        base.facts.staleSets = [.megolmBackupV1: [id]]
        base.facts.planned = [.keyBackup(.enabled), .defaultKey(.unconditional(to: id))]
        base.facts.backup.before = VersionRead.none
        base.facts.backup.winner = .theirs(server)
        base.facts.backup.carry = .carry(version)
        base.facts.backup.heldInReplaced = 4
        base.facts.backup.winnerKeyLooks = 2
        base.facts.pendingEnd = .concurrentReset
        base.pendingCrash = .afterCompensation(2)
        let stages: [PhaseStage] = [
            .entering, .reading(CheckProgress(results: [.document(.absent), .version(.version(server))])), .publishing,
            .patching(PatchProgress(patches: [.keyBackup(.enabled)], index: 0, document: .frozen(DocumentWrite(content: JSONObject())), rounds: 2)),
            .signing(DeviceSignature(body: JSONObject(), signer: "ed25519:x", misses: 1)), .backup(.signingConfirm(version, signer: "ed25519:y", attempts: 1)),
            .waiting,
        ]
        let payloads = stages.map { base.at($0) } + [IdentityOperationPayload(operation: base.operation, kind: .bootstrapCrossSigning)]

        // Act
        let decoded = try payloads.map { try IdentityOperationPayload(json: try JSONDocument.parse($0.jsonValue().encoded()).root) }

        // Assert
        #expect(decoded == payloads)
        #expect(decoded.first?.facts.seenDefault == DefaultKeyName.none)
        #expect(decoded.last?.facts.seenDefault == nil)
    }

    /// A payload persisted before `enableBackup` counted its reads of a winner's key (no `winnerKeyLooks` member)
    /// still decodes, as an operation that has made no such read yet, with every other fact as it was.
    @Test func payloadWithoutWinnerKeyLooksDecodesAsNoReadYet() throws {
        // Arrange
        let version = try BackupVersionID("7")
        let server = ServerBackupVersion(version: version, algorithm: "m.megolm_backup.v1.curve25519-aes-sha2", authData: JSONObject(), count: 3)
        var payload = IdentityOperationPayload(operation: try IntentID(bytes: Array(repeating: 6, count: 16)), kind: .enableBackup)
        payload.facts.backup.winner = .theirs(server)
        let encoded = Self.removing(["facts", "backup", "winnerKeyLooks"], from: payload.jsonValue())

        // Act
        let decoded = try IdentityOperationPayload(json: try JSONDocument.parse(encoded.encoded()).root)

        // Assert
        #expect(encoded != payload.jsonValue())
        #expect(decoded.facts.backup.winnerKeyLooks == 0)
        #expect(decoded == payload)
    }

    /// `value` without the member at `path`.
    private static func removing(_ path: [JSONKey], from value: JSONValue) -> JSONValue {
        guard let head = path.first, case .object(let object) = value else {
            return value
        }
        let rest = Array(path.dropFirst())
        let members = object.members.compactMap { member -> JSONObject.Member? in
            guard member.key == head else {
                return member
            }
            return rest.isEmpty ? nil : JSONObject.Member(key: member.key, value: removing(rest, from: member.value))
        }
        return .object(JSONObject(members: members))
    }

    /// Every shape of material comes back from its layout with the same bytes, and a layout with a trailing byte
    /// or an unknown tag is refused, never read as something else.
    @Test func materialLayoutRoundTripsAndRefusesDefects() throws {
        // Arrange
        var generator = SystemRandomNumberGenerator()
        let seeds = try CrossSigningSeeds.generate()
        let key = SecretStorageKey.generate(using: &generator)
        let backup = try PrivateKeyMaterial(RandomBytes.secret(count: 32, using: &generator))
        let materials: [OperationMaterial] = [.empty, .crossSigning(seeds), .reset(seeds, key), .secretStorageKey(key), .backup(backup, .notEntered), .backup(backup, .key(key))]
        let layouts = materials.map { $0.cryptoState.withSecretBytes { $0 } }

        // Act
        let reread = try layouts.map { try OperationMaterial(cryptoState: SecretBytes($0)).cryptoState.withSecretBytes { $0 } }
        let trailing = Result { () throws(CryptoStateDecodingError) in try OperationMaterial(cryptoState: SecretBytes(layouts[3] + [0])) }
        let unknown = Result { () throws(CryptoStateDecodingError) in try OperationMaterial(cryptoState: SecretBytes([9])) }

        // Assert
        #expect(reread == layouts)
        #expect(layouts.map(\.count) == [1, 97, 130, 34, 34, 67])
        #expect(throws: CryptoStateDecodingError.trailingBytes) { try trailing.get() }
        #expect(throws: CryptoStateDecodingError.invalidTag(9)) { try unknown.get() }
    }

    /// Step codes: running steps are their numbers, compensation step k is 100 + k, an end is 1000 + its code;
    /// a code in no range is a corrupt row.
    @Test func journalStepCodesRoundTripAndRefuseOtherCodes() throws {
        // Arrange
        let codes: [JournalStepCode] = [.running(try JournalStepNumber(13)), .compensating(3), .ended(.backupVersionChanged), .ended(.succeeded)]

        // Act
        let stored = codes.map(\.rawValue)
        let read = try stored.map { try JournalStepCode(stored: $0) }
        let refused = [0, 100, 500, 1000, 2000].map { code in
            (try? JournalStepCode(stored: Int64(code))) == nil
        }

        // Assert
        #expect(stored == [13, 103, 1011, 1001])
        #expect(read == codes)
        #expect(refused == [true, true, true, true, true])
    }
}

/// A write phase's resume target.
private struct ResumeLink: Equatable {
    /// The write's step number.
    let from: Int64
    /// The check's step number.
    let to: Int64
}
