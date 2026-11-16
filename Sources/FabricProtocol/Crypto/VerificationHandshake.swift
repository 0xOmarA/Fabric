package import FabricCore
package import FabricJSON

/// An `m.key.verification.request` to a device.
package struct VerificationRequest: Sendable, Hashable {
    /// The requesting device.
    package var fromDevice: DeviceId
    /// The methods the requester supports.
    package var methods: [VerificationMethod]
    /// When the request was made, in milliseconds since the epoch; a request that is too old or too far in
    /// the future is ignored.
    package var timestamp: Int64?

    /// A request.
    package init(fromDevice: DeviceId, methods: [VerificationMethod], timestamp: Int64? = nil) {
        self.fromDevice = fromDevice
        self.methods = methods
        self.timestamp = timestamp
    }

    /// Reads the members; the device and methods are required.
    static func read(from fields: inout ContentFields) throws(JSONDecodingError) -> VerificationRequest {
        VerificationRequest(
            fromDevice: try fields.required("from_device", as: DeviceId.self),
            methods: try fields.required("methods", as: [VerificationMethod].self),
            timestamp: fields.lenient("timestamp", as: Int64.self).flatMap(WireNumber.instant)?.milliseconds)
    }

    /// Writes the members.
    func write(into writer: inout ContentWriter) {
        writer.write("from_device", fromDevice)
        writer.write("methods", methods)
        writer.writeIfPresent("timestamp", timestamp)
    }
}

/// An `m.key.verification.ready`.
package struct VerificationReady: Sendable, Hashable {
    /// The device that is ready.
    package var fromDevice: DeviceId
    /// The methods both sides support, from the sender's side.
    package var methods: [VerificationMethod]

    /// A ready notice.
    package init(fromDevice: DeviceId, methods: [VerificationMethod]) {
        self.fromDevice = fromDevice
        self.methods = methods
    }

    /// Reads the members; both are required.
    static func read(from fields: inout ContentFields) throws(JSONDecodingError) -> VerificationReady {
        VerificationReady(
            fromDevice: try fields.required("from_device", as: DeviceId.self),
            methods: try fields.required("methods", as: [VerificationMethod].self))
    }

    /// Writes the members.
    func write(into writer: inout ContentWriter) {
        writer.write("from_device", fromDevice)
        writer.write("methods", methods)
    }
}

/// An `m.key.verification.start`.
package struct VerificationStart: Sendable, Hashable {
    /// The device that starts the method.
    package var fromDevice: DeviceId
    /// The method and its parameters.
    package var method: StartMethod
    /// The method to fall back to, when given.
    package var nextMethod: String?

    /// A start.
    package init(fromDevice: DeviceId, method: StartMethod, nextMethod: String? = nil) {
        self.fromDevice = fromDevice
        self.method = method
        self.nextMethod = nextMethod
    }

    /// Reads the members; the device and method are required.
    static func read(from fields: inout ContentFields) throws(JSONDecodingError) -> VerificationStart {
        let fromDevice = try fields.required("from_device", as: DeviceId.self)
        let method = try StartMethod.read(from: &fields)
        return VerificationStart(
            fromDevice: fromDevice, method: method, nextMethod: fields.lenient("next_method", as: String.self))
    }

    /// Writes the members.
    func write(into writer: inout ContentWriter) {
        writer.write("from_device", fromDevice)
        method.write(into: &writer)
        writer.writeIfPresent("next_method", nextMethod)
    }
}

/// The method of a verification start, with the parameters only that method has.
package enum StartMethod: Sendable, Hashable {
    /// `m.sas.v1`.
    case sasV1(SasStart)
    /// `m.reciprocate.v1`: the scanning side of a QR code verification.
    case reciprocateV1(secret: String)
    /// A method Fabric knows whose parameters are missing or malformed; the state machine answers it with
    /// `m.invalid_message`. Its members stay in the content's `extensions`.
    case incomplete(method: String)
    /// A method Fabric does not know; its members stay in the content's `extensions`.
    case unknown(String)

    /// Reads `method` and what the method needs; a known method with unusable parameters is `.incomplete`
    /// and takes none of its members.
    static func read(from fields: inout ContentFields) throws(JSONDecodingError) -> StartMethod {
        let method = try fields.required("method", as: String.self)
        var trial = fields
        switch method {
        case "m.sas.v1":
            guard let start = try? SasStart.read(from: &trial) else {
                return .incomplete(method: method)
            }
            fields = trial
            return .sasV1(start)
        case "m.reciprocate.v1":
            guard let secret = try? trial.required("secret", as: String.self) else {
                return .incomplete(method: method)
            }
            fields = trial
            return .reciprocateV1(secret: secret)
        default:
            return .unknown(method)
        }
    }

    /// Writes `method` and its parameters.
    func write(into writer: inout ContentWriter) {
        switch self {
        case .sasV1(let start):
            writer.write("method", "m.sas.v1")
            start.write(into: &writer)
        case .reciprocateV1(let secret):
            writer.write("method", "m.reciprocate.v1")
            writer.write("secret", secret)
        case .incomplete(let method), .unknown(let method):
            writer.write("method", method)
        }
    }
}

/// An `m.key.verification.request` sent as an `m.room.message` in a room.
package struct InRoomVerificationRequest: Sendable, Hashable {
    /// The requesting device.
    package var fromDevice: DeviceId
    /// The methods the requester supports.
    package var methods: [VerificationMethod]
    /// The user the request is for.
    package var to: UserId

    /// A request.
    package init(fromDevice: DeviceId, methods: [VerificationMethod], to: UserId) {
        self.fromDevice = fromDevice
        self.methods = methods
        self.to = to
    }

    /// Reads the members; all three are required.
    package static func read(from fields: inout ContentFields) throws(JSONDecodingError) -> InRoomVerificationRequest {
        InRoomVerificationRequest(
            fromDevice: try fields.required("from_device", as: DeviceId.self),
            methods: try fields.required("methods", as: [VerificationMethod].self),
            to: try fields.required("to", as: UserId.self))
    }

    /// Writes the members.
    package func write(into writer: inout ContentWriter) {
        writer.write("from_device", fromDevice)
        writer.write("methods", methods)
        writer.write("to", to)
    }
}

/// A verification method.
package enum VerificationMethod: OpenStringEnum {
    /// `m.sas.v1`: emoji or decimal comparison.
    case sasV1
    /// `m.qr_code.show.v1`: this side shows a QR code.
    case qrCodeShowV1
    /// `m.qr_code.scan.v1`: this side scans a QR code.
    case qrCodeScanV1
    /// `m.reciprocate.v1`: the answer to a scanned QR code.
    case reciprocateV1
    /// A method Fabric does not know.
    case unknown(String)

    /// The known methods.
    package static var knownCases: [VerificationMethod] { [.sasV1, .qrCodeShowV1, .qrCodeScanV1, .reciprocateV1] }

    /// The wire value.
    package var wireValue: String {
        switch self {
        case .sasV1: "m.sas.v1"
        case .qrCodeShowV1: "m.qr_code.show.v1"
        case .qrCodeScanV1: "m.qr_code.scan.v1"
        case .reciprocateV1: "m.reciprocate.v1"
        case .unknown(let value): value
        }
    }
}
