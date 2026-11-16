internal import FabricCore
package import FabricJSON
import FabricProtocol

/// A device authorisation request body (RFC 8628): the client and the scope it asks for.
package struct DeviceAuthorizationRequest: Sendable, Hashable {
    /// The client ID.
    package let clientId: String
    /// The scope, as for the authorisation code grant.
    package let scope: String

    /// A request.
    package init(clientId: String, scope: String) {
        self.clientId = clientId
        self.scope = scope
    }

    /// The `application/x-www-form-urlencoded` body.
    package var form: FormBody {
        FormBody(fields: [QueryItem(name: "client_id", value: clientId), QueryItem(name: "scope", value: scope)])
    }
}

/// The device authorisation endpoint's answer: what to show the user and how to poll.
package struct DeviceAuthorizationResponse: JSONCodable, Sendable, Equatable {
    /// The device code to poll with.
    package let deviceCode: DeviceCode
    /// The short code the user types.
    package let userCode: String
    /// Where the user goes.
    package let verificationURI: String
    /// The same with the user code embedded, for a QR image.
    package let verificationURIComplete: String?
    /// Seconds until the device code expires.
    package let expiresIn: Int64
    /// The polling interval in seconds, when the server states one (5 by default).
    package let interval: Int64?
    /// Members the specification does not define here, kept verbatim.
    package let extensions: JSONObject

    /// A response.
    package init(
        deviceCode: DeviceCode, userCode: String, verificationURI: String, verificationURIComplete: String? = nil,
        expiresIn: Int64, interval: Int64? = nil, extensions: JSONObject = JSONObject()
    ) {
        self.deviceCode = deviceCode
        self.userCode = userCode
        self.verificationURI = verificationURI
        self.verificationURIComplete = verificationURIComplete
        self.expiresIn = expiresIn
        self.interval = interval
        self.extensions = extensions
    }

    /// Decodes the object.
    package init(json: JSONView) throws(JSONDecodingError) {
        deviceCode = try json.decode(DeviceCode.self, at: "device_code")
        userCode = try json.decode(String.self, at: "user_code")
        verificationURI = try json.decode(String.self, at: "verification_uri")
        verificationURIComplete = try json.decodeOptional(String.self, at: "verification_uri_complete")
        expiresIn = WireNumber.integer(try json.decode(Int64.self, at: "expires_in"))
        interval = try json.decodeOptional(Int64.self, at: "interval").map(WireNumber.integer)
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the object.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                JSONObject.Member(key: "device_code", value: deviceCode.jsonValue()),
                JSONObject.Member(key: "user_code", value: .string(userCode)),
                JSONObject.Member(key: "verification_uri", value: .string(verificationURI)),
                verificationURIComplete.map { JSONObject.Member(key: "verification_uri_complete", value: .string($0)) },
                JSONObject.Member(key: "expires_in", value: expiresIn.jsonValue()),
                interval.map { JSONObject.Member(key: "interval", value: $0.jsonValue()) },
            ], extensions: extensions)
    }

    /// The keys this model reads.
    private static let modelledKeys: Set<JSONKey> = [
        "device_code", "user_code", "verification_uri", "verification_uri_complete", "expires_in", "interval",
    ]
}

/// A device code (RFC 8628): a secret that only the polling client holds. Unloggable.
package struct DeviceCode: JSONCodable, Sendable, Equatable, CustomReflectable {
    /// The code text.
    private let text: String

    /// Wraps a code received from the server.
    package init(_ text: String) {
        self.text = text
    }

    /// Decodes a JSON string.
    package init(json: JSONView) throws(JSONDecodingError) {
        text = try json.string()
    }

    /// Encodes the code text, for the round trip of spec examples.
    package func jsonValue() -> JSONValue {
        .string(text)
    }

    /// The code for the token request body.
    package func revealForTokenRequest() -> String { text }

    /// An empty mirror: reflection shows only the type name.
    package var customMirror: Mirror { Mirror(self, children: []) }
}
