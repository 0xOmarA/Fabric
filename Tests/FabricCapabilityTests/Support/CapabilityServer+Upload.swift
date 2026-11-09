import FabricJSON
import FabricTestHarness
import Foundation

/// Media a capability test puts on tuwunel as one of its people, straight at the server. It lives with the tests
/// rather than the harness: only Fabric's media locator spells a media path among the sources (lint L14, ES1).
extension CapabilityServer {
    /// Uploads `data` as `account` straight at tuwunel (`POST /_matrix/media/v3/upload`); its `mxc://` URI.
    func upload(_ data: Data, contentType: String, as account: TestAccount) async throws -> String {
        let path = "/_matrix/media/v3/upload"
        let request = RawAdminRequest(method: .post, path: path, upload: RawAdminRequest.Upload(data: data, contentType: contentType))
        let root = try await tenant.request(request, as: account).requiring(status: 200..<300, path: path).document().root
        return try root.decode(String.self, at: "content_uri")
    }
}

/// Pictures a capability test uploads or picks.
enum CapabilityPictures {
    /// A 1 by 1 pixel opaque PNG.
    static let png = Data(
        base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==") ?? Data()
}
