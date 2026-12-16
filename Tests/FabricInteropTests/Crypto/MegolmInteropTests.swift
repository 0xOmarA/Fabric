import FabricCore
import FabricCrypto
import FabricJSON
import FabricTestTime
import Testing

/// Megolm between Fabric and vodozemac 0.10 (EI 4.1 level L2): session keys, exports and messages in both
/// directions, including starts just before the 2^16 and 2^24 re-seeding boundaries of the ratchet.
@Suite(.serialized) struct MegolmInteropTests {
    /// The plaintext of event `number`.
    private static func event(_ number: UInt32) -> [UInt8] {
        Array("event \(number)".utf8)
    }

    /// Imports and exports agree with vodozemac both ways. From a vodozemac session key Fabric decrypts
    /// vodozemac's messages; Fabric's export of that session at an index is byte-identical to vodozemac's
    /// `export_at`, starts at that index in both, and refuses the index before it. From Fabric session keys
    /// that start just below 2^16 and 2^24, vodozemac decrypts every Fabric message across the boundary,
    /// a vodozemac session built from Fabric's outbound state produces the same ciphertext and MAC, and
    /// vodozemac's export of Fabric's session decrypts in Fabric.
    @Test func megolmExportImportAgreeWithVodozemac() async throws {
        // Arrange
        var generator = SplitMix64(seed: 0x3E_601)
        let boundaryStarts: [UInt32] = [65_530, 16_777_210]
        let fabricSessions = try boundaryStarts.map { start in
            MegolmOutboundState(
                ratchet: try MegolmRatchet(
                    parts: RandomBytes.secret(count: MegolmRatchet.length, using: &generator), index: MessageIndex(start)),
                signingKey: try Ed25519PrivateKey.generate(using: &generator))
        }

        // Act
        let outcome = try await Vodozemac.with { vodozemac in
            MegolmOutcome(
                fromVodozemac: try await Self.vodozemacToFabric(vodozemac),
                fromFabric: try await fabricSessions.asyncMap { try await Self.fabricToVodozemac($0, vodozemac) })
        }

        // Assert
        #expect(outcome.fromVodozemac.decrypted == [0, 1, 255, 256, 257, 299].map { Decision.accepted(Self.event($0)) })
        #expect(outcome.fromVodozemac.exportsIdentical == [true, true, true, true, true])
        #expect(outcome.fromVodozemac.firstKnownIndices == [0, 1, 255, 256, 299])
        #expect(outcome.fromVodozemac.importedDecrypt == [0, 1, 255, 256, 299].map { Decision.accepted(Self.event($0)) })
        #expect(outcome.fromVodozemac.importedRefuseEarlier == [true, true, true, true, true])
        #expect(outcome.fromVodozemac.vodozemacImportsFabricExport == [0, 1, 255, 256, 299].map { Decision.accepted(Self.event($0)) })
        #expect(outcome.fromFabric.map(\.firstKnownIndex) == boundaryStarts)
        #expect(outcome.fromFabric.map(\.decrypted) == boundaryStarts.map { start in (start..<start + 12).map { Decision.accepted(Self.event($0)) } })
        #expect(outcome.fromFabric.map(\.sameCiphertextAndMac) == [true, true])
        #expect(outcome.fromFabric.map(\.exportDecrypts) == boundaryStarts.map { Decision.accepted(Self.event($0 + 11)) })
    }

    /// What the vodozemac-to-Fabric half observed.
    private struct VodozemacSide: Sendable {
        /// Fabric's decisions on vodozemac messages at the sampled indices.
        let decrypted: [Decision]
        /// Whether Fabric's export equals vodozemac's `export_at` at each sampled index.
        let exportsIdentical: [Bool]
        /// The first known index of Fabric's import of each vodozemac export.
        let firstKnownIndices: [UInt32]
        /// Fabric's import of each export decrypting the message at that index.
        let importedDecrypt: [Decision]
        /// Whether that import refuses the index before it (true at index 0, which has none).
        let importedRefuseEarlier: [Bool]
        /// vodozemac's import of each Fabric export decrypting the message at that index.
        let vodozemacImportsFabricExport: [Decision]
    }

    /// What one Fabric-to-vodozemac session observed.
    private struct FabricSide: Sendable {
        /// vodozemac's first known index for Fabric's session key.
        let firstKnownIndex: UInt32
        /// vodozemac's decisions on twelve consecutive Fabric messages.
        let decrypted: [Decision]
        /// Whether a vodozemac session built from Fabric's state encrypts the first message to the same
        /// version, payload and MAC (signatures differ: CryptoKit signs randomised).
        let sameCiphertextAndMac: Bool
        /// Fabric's decision on the last message using vodozemac's export of Fabric's session.
        let exportDecrypts: Decision
    }

    /// Both halves.
    private struct MegolmOutcome: Sendable {
        /// vodozemac sessions into Fabric.
        let fromVodozemac: VodozemacSide
        /// Fabric sessions into vodozemac.
        let fromFabric: [FabricSide]
    }

    /// A vodozemac outbound session sends 300 messages; Fabric imports its session key and exports.
    private static func vodozemacToFabric(_ vodozemac: Vodozemac) async throws -> VodozemacSide {
        let group = try await vodozemac.send("group_new", [:])
        let groupHandle = try group.member("group").int64()
        let sessionKey = try MegolmSessionKey(base64: try group.member("session_key").string())
        let messages = try await vodozemac.many(
            "group_encrypt",
            (UInt32(0)..<300).map { ["group": .number(JSONNumber(groupHandle)), "plaintext": .string(Base64.encode(event($0)))] }
        ).map { try MegolmMessage(base64: try $0.member("body").string()) }
        let inbound = try Megolm.inbound(from: sessionKey)
        let cache = MegolmRatchetCache()
        let decrypted = [0, 1, 255, 256, 257, 299].map { index in
            Decision.of { try Megolm.decryptNow(inbound, messages[index], cache: cache).plaintext.revealed }
        }
        let vodozemacInbound = try OracleVerdict(
            try await vodozemac.send("inbound_group_new", ["session_key": .string(try group.member("session_key").string())])
        ).handle()
        let sampled: [UInt32] = [0, 1, 255, 256, 299]
        var exportsIdentical: [Bool] = []
        var firstKnown: [UInt32] = []
        var importedDecrypt: [Decision] = []
        var refusesEarlier: [Bool] = []
        var vodozemacDecrypt: [Decision] = []
        for index in sampled {
            let theirs = try await vodozemac.send(
                "inbound_group_export", ["inbound": .number(JSONNumber(vodozemacInbound)), "index": .number(JSONNumber(Int(index)))])
            let theirExport = try MegolmExportedKey(base64: try theirs.member("exported").string())
            let ourExport = try Megolm.export(inbound, at: MessageIndex(index))
            exportsIdentical.append(theirExport.bytes.revealed == ourExport.bytes.revealed)
            let imported = try Megolm.inbound(importing: theirExport)
            firstKnown.append(imported.firstKnownIndex.value)
            importedDecrypt.append(
                Decision.of { try Megolm.decryptNow(imported, messages[Int(index)], cache: cache).plaintext.revealed })
            refusesEarlier.append(
                index == 0 || Decision.of { try Megolm.decryptNow(imported, messages[Int(index) - 1], cache: cache).plaintext.revealed } == .refused)
            let theirImport = try OracleVerdict(
                try await vodozemac.send(
                    "inbound_group_import", ["exported": .string(String(decoding: ourExport.base64.revealed, as: UTF8.self))])
            ).handle()
            vodozemacDecrypt.append(
                try OracleVerdict(
                    try await vodozemac.send(
                        "inbound_group_decrypt",
                        ["inbound": .number(JSONNumber(theirImport)), "body": .string(messages[Int(index)].base64)])
                ).decision)
        }
        return VodozemacSide(
            decrypted: decrypted, exportsIdentical: exportsIdentical, firstKnownIndices: firstKnown,
            importedDecrypt: importedDecrypt, importedRefuseEarlier: refusesEarlier, vodozemacImportsFabricExport: vodozemacDecrypt)
    }

    /// Fabric's outbound session sends twelve messages from its starting index; vodozemac imports its
    /// session key, a vodozemac twin of the outbound state encrypts the first message, and vodozemac's
    /// export of the last index decrypts in Fabric.
    private static func fabricToVodozemac(_ session: MegolmOutboundState, _ vodozemac: Vodozemac) async throws -> FabricSide {
        let start = session.nextIndex.value
        let sessionKey = try Megolm.sessionKey(session)
        let inbound = try await vodozemac.send(
            "inbound_group_new", ["session_key": .string(String(decoding: sessionKey.base64.revealed, as: UTF8.self))])
        let handle = try OracleVerdict(inbound).handle()
        let twin = try await vodozemac.send(
            "group_new",
            [
                "ratchet": .string(Base64.encode(session.ratchet.parts.revealed)),
                "seed": .string(Base64.encode(session.signingKey.seed.revealed)), "index": .number(JSONNumber(Int(start))),
            ])
        let twinMessage = try MegolmMessage(
            base64: try await vodozemac.send(
                "group_encrypt",
                ["group": .number(JSONNumber(try twin.member("group").int64())), "plaintext": .string(Base64.encode(event(start)))]
            ).member("body").string())
        var outbound = session
        var messages: [MegolmMessage] = []
        for number in start..<start + 12 {
            let encryption = try Megolm.encrypt(outbound, event(number))
            outbound = encryption.successor
            messages.append(encryption.message)
        }
        let decisions = try await vodozemac.many(
            "inbound_group_decrypt", messages.map { ["inbound": .number(JSONNumber(handle)), "body": .string($0.base64)] }
        ).map { try OracleVerdict($0).decision }
        let exported = try await vodozemac.send(
            "inbound_group_export", ["inbound": .number(JSONNumber(handle)), "index": .number(JSONNumber(Int(start + 11)))])
        let imported = try Megolm.inbound(importing: try MegolmExportedKey(base64: try exported.member("exported").string()))
        return FabricSide(
            firstKnownIndex: UInt32(try inbound.member("first_known_index").int64()), decrypted: decisions,
            sameCiphertextAndMac: twinMessage.bytes.dropLast(64) == messages[0].bytes.dropLast(64),
            exportDecrypts: Decision.of {
                try Megolm.decryptNow(imported, messages[11], cache: MegolmRatchetCache()).plaintext.revealed
            })
    }
}

extension Array {
    /// `transform` applied to each element in order, awaiting each before the next.
    func asyncMap<T>(_ transform: (Element) async throws -> T) async rethrows -> [T] {
        var results: [T] = []
        for element in self {
            results.append(try await transform(element))
        }
        return results
    }
}
