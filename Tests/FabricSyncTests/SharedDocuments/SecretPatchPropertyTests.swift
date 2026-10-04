import FabricCore
import FabricJSON
import FabricProtocol
import FabricSync
import FabricWork
import Testing

/// Secret-document patches from two devices racing on one server document (DC 13.3, attacks
/// R2-NOTIFICATIONS-07, R2-NOTIFICATIONS-08).
///
/// Weaker oracle: no counterpart edits secret documents with typed patches, so the server is a linearizable
/// in-memory document and the devices run DC 13.2's fetch, merge, put and verify through the same
/// `SharedDocumentMerge` functions the kinds use, interleaved request by request.
struct SecretPatchPropertyTests {
    /// Over 2,000 random schedules of random `addEncryption` and `removeEncryption` patches from two devices,
    /// each on its own key IDs: every write a device makes keeps the other device's entries, a third party's
    /// entries and every unknown field exactly as in the copy it merged onto; and every schedule in which no
    /// device's stale write lands after the other has already read back its own write (the one interleaving
    /// whole-value writes cannot detect, DC 13.2) ends with each device's entries exactly as its own patches
    /// left them.
    @Test func secretPatchesTouchOnlyTheirKeyIds() throws {
        // Arrange
        var generator = SplitMix64(seed: 0x5EC2_E7A7)
        let runs = try (0..<2_000).map { _ in try RacingDevices.random(using: &generator) }

        // Act
        let results = try runs.map { run in try run.race(using: &generator) }

        // Assert
        #expect(results.flatMap(\.foreignChanges).isEmpty)
        #expect(results.flatMap(\.finalMismatches).isEmpty)
        #expect(results.filter { $0.verdict == .checked }.count > 1_000)
        #expect(results.map(\.remerges).reduce(0, +) > 100)
    }
}

/// One random race: a base document and each device's patches.
private struct RacingDevices {
    /// The key IDs each device owns.
    static let ownKeyIDs = [["a0", "a1", "a2", "a3"], ["b0", "b1", "b2", "b3"]]
    /// Key IDs of a third party neither device touches.
    static let thirdPartyKeyIDs = ["c0", "c1"]

    /// The document both devices start from.
    let base: JSONObject
    /// Each device's patches, in the order it issues them.
    let patches: [[SecretPatch]]

    /// A random base with entries under some key IDs of every owner and unknown fields, and one to four
    /// patches per device.
    static func random(using generator: inout SplitMix64) throws -> RacingDevices {
        let keyIDs = ownKeyIDs.flatMap { $0 } + thirdPartyKeyIDs
        let entries = keyIDs.filter { _ in Bool.random(using: &generator) }.map { id in
            JSONObject.Member(key: JSONKey(id), value: ciphertext(using: &generator))
        }
        let base = JSONObject(members: [
            JSONObject.Member(key: "encrypted", value: .object(JSONObject(members: entries))),
            JSONObject.Member(key: "org.example.unknown", value: ["kept": .number(JSONNumber(Int64.random(in: 0...99, using: &generator)))]),
        ])
        let patches = try ownKeyIDs.map { ids in
            try (0..<Int.random(in: 1...4, using: &generator)).map { _ in try patch(over: ids, using: &generator) }
        }
        return RacingDevices(base: base, patches: patches)
    }

    /// One random patch of the key IDs `ids`: an addition, a removal, or both.
    static func patch(over ids: [String], using generator: inout SplitMix64) throws -> SecretPatch {
        let added = try ids.randomElement(using: &generator).map { try SecretStorageKeyID($0) }
        let removable = ids.filter { $0 != added?.rawValue }
        let removals = try Set(removable.filter { _ in Int.random(in: 0..<3, using: &generator) == 0 }.map { try SecretStorageKeyID($0) })
        switch Int.random(in: 0..<3, using: &generator) {
        case 0:
            return SecretPatch.addEncryption(SecretCopy(keyID: try required(added), encrypted: try object(ciphertext(using: &generator))))
        case 1 where !removals.isEmpty:
            return try SecretPatch(addition: nil, removals: removals)
        default:
            return try SecretPatch(
                addition: SecretCopy(keyID: try required(added), encrypted: try object(ciphertext(using: &generator))), removals: removals)
        }
    }

    /// A random encrypted object with an unknown field.
    static func ciphertext(using generator: inout SplitMix64) -> JSONValue {
        [
            "iv": .string("iv\(generator.next() % 1_000)"), "ciphertext": .string("ct\(generator.next())"),
            "mac": .string("mac\(generator.next() % 1_000)"), "org.example.note": true,
        ]
    }

    /// The object of a value built as one.
    static func object(_ value: JSONValue) throws -> JSONObject {
        guard case .object(let object) = value else {
            throw PropertyFailure.notAnObject
        }
        return object
    }

    /// A value that must be present.
    static func required<Value>(_ value: Value?) throws -> Value {
        guard let value else {
            throw PropertyFailure.missing
        }
        return value
    }

    /// Runs both devices against one server, choosing at random whose request goes next.
    func race(using generator: inout SplitMix64) throws -> RaceResult {
        var server = RaceServer(document: base)
        var devices = try patches.enumerated().map { index, list in
            RaceDevice(index: index, edits: try list.map { try KeyedDocumentEdit(.secret(.crossSigningMaster, $0)) })
        }
        var result = RaceResult()
        while let index = devices.indices.filter({ !devices[$0].isDone }).randomElement(using: &generator) {
            try devices[index].step(on: &server, others: devices.filter { $0.index != index }, result: &result)
        }
        guard result.verdict == .checked else {
            return result
        }
        let final = Self.entries(of: server.document)
        let expected = devices.map { device in device.expectedEntries(from: Self.entries(of: base), ownIDs: Self.ownKeyIDs[device.index]) }
        let owners = Self.ownKeyIDs + [Self.thirdPartyKeyIDs]
        let wanted = expected + [Self.entries(of: base).filter { Self.thirdPartyKeyIDs.contains($0.key) }]
        result.finalMismatches = zip(owners, wanted).compactMap { ids, entries in
            final.filter { ids.contains($0.key) } == entries ? nil : "\(ids): \(final) != \(entries)"
        }
        if server.document["org.example.unknown"] != base["org.example.unknown"] {
            result.finalMismatches.append("unknown field changed")
        }
        return result
    }

    /// A document's `encrypted` entries by key ID.
    static func entries(of document: JSONObject) -> [String: JSONValue] {
        guard case .some(.object(let map)) = document["encrypted"] else {
            return [:]
        }
        return Dictionary(map.members.map { ($0.key.rawValue, $0.value) }, uniquingKeysWith: { _, last in last })
    }
}

/// The server's one document and its write counter.
private struct RaceServer {
    /// The document.
    var document: JSONObject
    /// Writes so far.
    var version = 0
}

/// One device working through its edits.
private struct RaceDevice {
    /// Which device.
    let index: Int
    /// Its edits.
    let edits: [KeyedDocumentEdit]
    /// The edit it works on.
    var current = 0
    /// Where that edit stands.
    var stage = RaceStage.fetch
    /// Overwritten rounds of the current edit.
    var rounds = 0
    /// The server versions of its writes that it read back as present.
    var verifiedWrites: [Int] = []

    /// Whether every edit is done.
    var isDone: Bool { current == edits.count }

    /// Issues the device's next request.
    mutating func step(on server: inout RaceServer, others: [RaceDevice], result: inout RaceResult) throws {
        let edit = edits[current]
        switch stage {
        case .fetch:
            try merge(edit, onto: server.document, version: server.version, result: &result)
        case .put(let written, let base, let baseVersion):
            if others.contains(where: { $0.verifiedWrites.contains { $0 > baseVersion } }) {
                result.verdict = .undetectableOverwrite
            }
            result.foreignChanges += Self.foreignChanges(from: base, to: written, ownIDs: RacingDevices.ownKeyIDs[index])
            server.document = written
            server.version += 1
            stage = .verify(server.version)
        case .verify(let version):
            guard !SharedDocumentMerge.isEffectPresent(edit, in: .present(server.document)) else {
                verifiedWrites.append(version)
                finishEdit()
                return
            }
            rounds += 1
            result.remerges += 1
            guard rounds < 5 else {
                result.verdict = .concurrentEditing
                finishEdit()
                return
            }
            try merge(edit, onto: server.document, version: server.version, result: &result)
        }
    }

    /// The entries of the device's key IDs once all its patches applied in order to `base`.
    func expectedEntries(from base: [String: JSONValue], ownIDs: [String]) -> [String: JSONValue] {
        edits.reduce(base.filter { ownIDs.contains($0.key) }) { entries, edit in
            guard case .secret(_, let patch) = edit.edit else {
                return entries
            }
            let added = patch.addition.map { entries.merging([($0.keyID.rawValue, JSONValue.object($0.encrypted))]) { _, new in new } } ?? entries
            return added.filter { entry in !patch.removals.contains { $0.rawValue == entry.key } }
        }
    }

    /// Merges the edit onto the copy just read.
    private mutating func merge(_ edit: KeyedDocumentEdit, onto document: JSONObject, version: Int, result: inout RaceResult) throws {
        switch SharedDocumentMerge.merge(edit, onto: .present(document), policy: .waitForUser) {
        case .write(.content(let written)):
            stage = .put(written, base: document, baseVersion: version)
        case .alreadyApplied:
            verifiedWrites.append(version)
            finishEdit()
        case .write(.pushRule), .write(.tag), .needsAttention, .preconditionFailed:
            throw PropertyFailure.unexpectedMerge
        }
    }

    /// Moves to the next edit.
    private mutating func finishEdit() {
        current += 1
        stage = .fetch
        rounds = 0
    }

    /// What a write changed outside the device's own key IDs: other entries and other fields.
    private static func foreignChanges(from base: JSONObject, to written: JSONObject, ownIDs: [String]) -> [String] {
        let before = RacingDevices.entries(of: base).filter { !ownIDs.contains($0.key) }
        let after = RacingDevices.entries(of: written).filter { !ownIDs.contains($0.key) }
        let fields = Set(base.keys + written.keys).filter { $0 != "encrypted" && base[$0] != written[$0] }
        return (before == after ? [] : ["entries \(before) became \(after)"]) + fields.map { "field \($0.rawValue)" }
    }
}

/// Where a device's current edit stands.
private enum RaceStage {
    /// Read the latest copy next.
    case fetch
    /// Write this merge of the copy read at `baseVersion`.
    case put(JSONObject, base: JSONObject, baseVersion: Int)
    /// Read back the write that made `version`.
    case verify(Int)
}

/// What one race showed.
private struct RaceResult {
    /// Changes a write made outside its device's key IDs.
    var foreignChanges: [String] = []
    /// Final entries that differ from what the patches left.
    var finalMismatches: [String] = []
    /// Overwritten rounds merged again.
    var remerges = 0
    /// Whether the final document is checked.
    var verdict = RaceVerdict.checked
}

/// Whether a race's final document can be checked.
private enum RaceVerdict: Equatable {
    /// Every overwrite was visible to a read-back, so every patch must have survived.
    case checked
    /// A stale write landed after the other device had already read back its own write.
    case undetectableOverwrite
    /// An edit was overwritten in five rounds and ended with `concurrentEditing`.
    case concurrentEditing
}

/// Why the property test itself stopped.
private enum PropertyFailure: Error {
    /// A ciphertext was not built as an object.
    case notAnObject
    /// A value the generator always makes was missing.
    case missing
    /// A secret patch merged into something other than a content write or no-op.
    case unexpectedMerge
}

/// A small seeded generator, so a failing schedule repeats.
struct SplitMix64: RandomNumberGenerator {
    /// The state.
    private var state: UInt64

    /// A generator from `seed`.
    init(seed: UInt64) {
        state = seed
    }

    /// The next 64 random bits.
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var mixed = state
        mixed = (mixed ^ (mixed >> 30)) &* 0xBF58_476D_1CE4_E5B9
        mixed = (mixed ^ (mixed >> 27)) &* 0x94D0_49BB_1331_11EB
        return mixed ^ (mixed >> 31)
    }
}
