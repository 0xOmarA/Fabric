package import FabricCore
package import FabricJSON

/// A client device
package struct ClientDevice: JSONCodable, Equatable {
    /// Identifier of this device.
    package let deviceId: DeviceId

    /// Display name set by the user for this device. Absent if no name has been set.
    package let displayName: String?

    /// The IP address where this device was last seen. (May be a few minutes out of date, for efficiency
    /// reasons).
    package let lastSeenIp: String?

    /// The timestamp (in milliseconds since the unix epoch) when this devices was last seen. (May be a few
    /// minutes out of date, for efficiency reasons).
    package let lastSeenTs: Int64?

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        deviceId: DeviceId,
        displayName: String? = nil,
        lastSeenIp: String? = nil,
        lastSeenTs: Int64? = nil,
        extensions: JSONObject = JSONObject()
    ) {
        self.deviceId = deviceId
        self.displayName = displayName
        self.lastSeenIp = lastSeenIp
        self.lastSeenTs = lastSeenTs
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        deviceId = try json.decode(DeviceId.self, at: "device_id")
        displayName = try json.decodeOptional(String.self, at: "display_name")
        lastSeenIp = try json.decodeOptional(String.self, at: "last_seen_ip")
        lastSeenTs = try json.decodeOptional(Int64.self, at: "last_seen_ts")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                JSONObject.Member(key: "device_id", value: deviceId.jsonValue()),
                displayName.map { JSONObject.Member(key: "display_name", value: $0.jsonValue()) },
                lastSeenIp.map { JSONObject.Member(key: "last_seen_ip", value: $0.jsonValue()) },
                lastSeenTs.map { JSONObject.Member(key: "last_seen_ts", value: $0.jsonValue()) },
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["device_id", "display_name", "last_seen_ip", "last_seen_ts"]
}
