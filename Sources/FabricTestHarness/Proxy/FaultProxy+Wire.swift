internal import FabricJSON
internal import Foundation

/// The bytes of the requests a listener served, as its client sent them (`Tests/Peers/proxy/wire.py`; BB-A18): the
/// method, the request target exactly as it arrived (never decoded), the HTTP version, every header in the client's
/// order and the body. The listener keeps them from `captureWire()` on, before any rule, profile or emulation sees a
/// request, so what a test compares is what left the client.
///
/// ```swift
/// try await proxy.captureWire()
/// // … the client works …
/// let sent = try await proxy.wire()
/// #expect(sent.allSatisfy { $0.header("Accept-Language") == "*" })
/// ```
extension FaultProxy {
    /// Makes the listener keep every request it serves from now on, as it arrived.
    package func captureWire() async throws(HarnessFailure) {
        _ = try await host.send("capture_wire", to: listener, ["on": .bool(true)])
    }

    /// The requests the listener kept whose log index is `since` or later, in the order they arrived; fails when the
    /// listener keeps none (`captureWire()` was not called).
    package func wire(since: Int = 0) async throws(HarnessFailure) -> [WireRequest] {
        let result = try await host.send("wire", to: listener, ["since": .number(JSONNumber(since))])
        return try ProxyHost.decoded("wire") { () throws(JSONDecodingError) in
            try result.member("requests").elements().map { element throws(JSONDecodingError) in try WireRequest(element) }
        }
    }
}

/// One request as its client sent it.
package struct WireRequest: Sendable, Equatable {
    /// Its position in the listener's request log.
    package let index: Int
    /// The method (`GET`).
    package let method: String
    /// The request target as sent: path and query, percent-encoding and all.
    package let target: String
    /// The HTTP version (`1.1`).
    package let version: String
    /// The headers in the order the client wrote them, each name and value as their bytes read as Latin-1.
    package let headers: [WireHeader]
    /// The body's bytes.
    package let body: [UInt8]

    /// A request from its parts.
    package init(index: Int, method: String, target: String, version: String, headers: [WireHeader], body: [UInt8]) {
        self.index = index
        self.method = method
        self.target = target
        self.version = version
        self.headers = headers
        self.body = body
    }

    /// Reads one kept request of the `wire` command's answer.
    init(_ view: JSONView) throws(JSONDecodingError) {
        index = try view.decode(Int.self, at: "index")
        method = try view.decode(String.self, at: "method")
        target = try view.decode(String.self, at: "target")
        version = try view.decode(String.self, at: "version")
        headers = try view.member("headers").elements().map { pair throws(JSONDecodingError) in
            let parts = try pair.decode([String].self)
            guard parts.count == 2 else {
                throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "wire.header")))
            }
            return WireHeader(name: parts[0], value: parts[1])
        }
        guard let decoded = Data(base64Encoded: try view.decode(String.self, at: "body")) else {
            throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "wire.body")))
        }
        body = Array(decoded)
    }

    /// The path of the target, before any `?`.
    package var path: String {
        target.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? target
    }

    /// The value of the first header named `name`, compared without case as HTTP names are.
    package func header(_ name: String) -> String? {
        headers.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.value
    }
}

/// One header line as sent.
package struct WireHeader: Sendable, Equatable {
    /// The name, as the client spelled it.
    package let name: String
    /// The value.
    package let value: String

    /// A header from its name and value.
    package init(name: String, value: String) {
        self.name = name
        self.value = value
    }
}
