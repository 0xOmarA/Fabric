import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricProtocol
import Foundation
import Testing

/// Device listings in the shapes real servers and other clients produce (EI 1.14; the owner's report 9 of 2026-11-22):
/// each is run through the `/keys/query` decoding and `DeviceKeysValidation`, and every one whose own signature over its
/// keys holds must be accepted, so its device gets the room's keys. The signed bytes are written out by hand here,
/// sorted and minimal, never produced by Fabric's canonical encoder, so a fault in that encoder cannot hide itself.
struct ListedDeviceShapesTests {
    /// Every shape a device may be listed in that other clients accept.
    static let acceptedShapes: [ListedShape] = ListedShape.accepted

    /// Each accepted shape decodes and validates, and the validated device names the listed keys.
    @Test(arguments: acceptedShapes)
    func aDeviceListedInAShapeOtherClientsAcceptIsAccepted(_ shape: ListedShape) throws {
        // Arrange
        let listing = try shape.listing()

        // Act
        let outcome = try listing.validate()

        // Assert
        guard case .accepted(let device) = outcome else {
            Issue.record("\(shape.name): \(outcome)")
            return
        }
        #expect(device.ed25519 == listing.signing.publicKey, "\(shape.name)")
        #expect(device.id.rawValue == listing.device, "\(shape.name)")
    }

    /// Shapes the specification says must not be trusted stay refused.
    @Test(arguments: ListedShape.refused)
    func aDeviceWhoseOwnSignatureFailsIsRefused(_ shape: ListedShape) throws {
        // Arrange
        let listing = try shape.listing()

        // Act
        let outcome = try listing.validate()

        // Assert
        #expect(outcome.isRefused, "\(shape.name)")
    }
}

/// One way a server lists a device, built from a fresh key pair.
struct ListedShape: Sendable, CustomTestStringConvertible {
    /// What the shape is, for the test's name.
    let name: String
    /// The device ID.
    let device: String
    /// Extra signed members, as canonical `"key":value` text, sorted in with the rest.
    let signedExtras: [(key: String, value: String)]
    /// Extra entries of `keys`, as canonical text.
    let extraKeys: [(key: String, value: String)]
    /// Text added to the listed object after the signed members: `unsigned`, other signers.
    let serverAdds: @Sendable (_ ownSignature: String) -> String
    /// A rewrite of the listed object's text, as a server's encoder might spell it.
    let respell: @Sendable (String) -> String
    /// The ID the server lists the object under, when not the device's own.
    let listedUnder: String?
    /// Whether the signature is made over other bytes than those listed (a forgery).
    let tampered: Bool

    /// A shape.
    init(
        _ name: String, device: String = "JLAFKJWSCS", signedExtras: [(key: String, value: String)] = [],
        extraKeys: [(key: String, value: String)] = [], serverAdds: @escaping @Sendable (String) -> String = { _ in "" },
        respell: @escaping @Sendable (String) -> String = { $0 }, listedUnder: String? = nil, tampered: Bool = false
    ) {
        self.name = name
        self.device = device
        self.signedExtras = signedExtras
        self.extraKeys = extraKeys
        self.serverAdds = serverAdds
        self.respell = respell
        self.listedUnder = listedUnder
        self.tampered = tampered
    }

    /// The test's description.
    var testDescription: String { name }

    /// The owner of every listed device.
    static let user = "@carol:example.org"

    /// The display-name and cross-signing additions every server makes.
    static let ordinaryAdds: @Sendable (String) -> String = { _ in
        #","unsigned":{"device_display_name":"Element Desktop: macOS"}"#
    }

    /// The shapes other clients accept.
    static let accepted: [ListedShape] = [
        ListedShape("plain, as a client uploads it"),
        ListedShape("with the server's display name", serverAdds: ordinaryAdds),
        ListedShape(
            "with a cross-signing signature beside its own",
            serverAdds: { _ in #","unsigned":{"device_display_name":"Phone"}"# }),
        ListedShape(
            "dehydrated, its ID the base64 of its key",
            device: "Xk3/q+Tz9w0bLr8nE2c1Hk7v+Y4oPa/MZ6d3sQjWfUg", signedExtras: [("dehydrated", "true")],
            serverAdds: { _ in #","unsigned":{}"# }),
        ListedShape(
            "the server escapes every slash", device: "AB/CD+EF", respell: { $0.replacingOccurrences(of: "/", with: #"\/"#) }),
        ListedShape(
            "the server escapes non-ASCII in the display name",
            serverAdds: { _ in #","unsigned":{"device_display_name":"Téléphone 😀"}"# }),
        ListedShape(
            "a display name cut inside an emoji", serverAdds: { _ in #","unsigned":{"device_display_name":"Phone \ud83d"}"# }),
        ListedShape("unsigned is not an object", serverAdds: { _ in #","unsigned":"none""# }),
        ListedShape("unsigned holds a fraction", serverAdds: { _ in #","unsigned":{"device_display_name":"x","age":1.5}"# }),
        ListedShape("a key of an algorithm Fabric does not know", extraKeys: [("org.example.pq:JLAFKJWSCS", #""bm90YWtleQ""#)]),
        ListedShape(
            "an older Ed25519 key listed beside the device's own",
            extraKeys: [("ed25519:OLDDEVICE", #""lEuiRJBit0IG6nUf5pUzWTUEsRVVe/HJkoKuEww9ULI""#)]),
        ListedShape(
            "a second Curve25519 key", extraKeys: [("curve25519:OLDDEVICE", #""3C5BFWi2Y8MaVvjM8M22DBmh24PmgR0nPvJOIArzgyI""#)]),
        ListedShape(
            "an algorithm Fabric does not know",
            signedExtras: [("algorithms", #"["m.olm.v1.curve25519-aes-sha2","m.megolm.v1.aes-sha2","org.example.megolm.v3"]"#)]),
        ListedShape(
            "signed members Fabric does not model",
            signedExtras: [("org.example.flags", #"{"level":3,"on":true,"tags":["a","b"]}"#), ("org.example.version", "2")]),
        ListedShape(
            "signatures by another user and by an unknown algorithm",
            serverAdds: { _ in #","unsigned":{"device_display_name":"Laptop"}"# }),
        ListedShape("pretty-printed with spaces", respell: { $0.replacingOccurrences(of: ",\"", with: ",\n  \"") }),
    ]

    /// Shapes that must stay refused.
    static let refused: [ListedShape] = [
        ListedShape("its own signature covers other keys", tampered: true),
        ListedShape("listed under another device's ID", listedUnder: "OTHERDEVICE"),
    ]

    /// Builds the listing with fresh keys.
    func listing() throws -> ListedDeviceFixture {
        let signing = try Ed25519PrivateKey.generate()
        let identity = try Curve25519PrivateKey.generate()
        let keys = Self.object(
            [("curve25519:\(device)", "\"\(identity.publicKey.base64)\""), ("ed25519:\(device)", "\"\(signing.publicKey.base64)\"")] + extraKeys)
        let defaults: [(key: String, value: String)] = [
            ("algorithms", #"["m.olm.v1.curve25519-aes-sha2","m.megolm.v1.aes-sha2"]"#), ("device_id", "\"\(device)\""),
            ("keys", keys), ("user_id", "\"\(Self.user)\""),
        ]
        let members = defaults.filter { member in !signedExtras.contains { $0.key == member.key } } + signedExtras
        let canonical = Self.object(members)
        let signedText = tampered ? canonical.replacingOccurrences(of: "m.megolm.v1.aes-sha2", with: "m.megolm.v1.aes-sha3") : canonical
        let signature = try signing.sign(Array(signedText.utf8)).base64
        let others = name.contains("another user")
            ? #","@dave:example.org":{"ed25519:DAVEKEY":"c2lnbmF0dXJl","org.example.alg:K1":"eA"}"# : ""
        let crossSigning = name.contains("cross-signing") ? #","ed25519:selfsigningkeybase64000000000000000000000":"c2ln""# : ""
        let ownSignatures = #"{"\#(Self.user)":{"ed25519:\#(device)":"\#(signature)"\#(crossSigning)}\#(others)}"#
        let body = String(canonical.dropFirst().dropLast())
        let listed = respell("{" + body + #","signatures":"# + ownSignatures + serverAdds(signature) + "}")
        let response = #"{"device_keys":{"\#(Self.user)":{"\#(respell(listedUnder ?? device))":"# + listed + "}},\"failures\":{}}"
        return ListedDeviceFixture(response: response, user: Self.user, device: listedUnder ?? device, signing: signing)
    }

    /// A canonical object of members whose values are canonical already: keys sorted by UTF-8 bytes.
    static func object(_ members: [(key: String, value: String)]) -> String {
        let sorted = members.sorted { Array($0.key.utf8).lexicographicallyPrecedes(Array($1.key.utf8)) }
        return "{" + sorted.map { "\"\($0.key)\":\($0.value)" }.joined(separator: ",") + "}"
    }
}

/// A built listing: a whole `/keys/query` answer naming one device.
struct ListedDeviceFixture {
    /// The answer's text.
    let response: String
    /// The owner.
    let user: String
    /// The ID the device is listed under.
    let device: String
    /// The device's signing key.
    let signing: Ed25519PrivateKey

    /// Decodes the answer as Fabric does and validates the one device.
    func validate() throws -> ShapeOutcome {
        let result = try DeviceKeysQueryResult(json: try JSONDocument.parse(Array(response.utf8)).root)
        let owner = try UserId(user)
        let id = try DeviceId(device)
        let decoded = try #require(result.devices[owner]?[id], "the device is in the answer")
        guard case .valid(let object, _) = decoded else {
            return .refused("malformed: \(decoded)")
        }
        switch DeviceKeysValidation.validate(object, listedAs: owner, device: id) {
        case .success(let device): return .accepted(device)
        case .failure(let rejection): return .refused(rejection.name)
        }
    }
}

/// What the check made of a listing.
enum ShapeOutcome {
    /// Accepted as this device.
    case accepted(ValidatedDevice)
    /// Refused, and why.
    case refused(String)

    /// Whether it was refused.
    var isRefused: Bool {
        if case .refused = self {
            return true
        }
        return false
    }
}
