package import Foundation
internal import CryptoKit
internal import FabricAPI
internal import FabricCore
internal import FabricNet
internal import Synchronization

package struct LatestResponse: Codable, Equatable, Sendable {
    let body: Data
    let checksum: String
    let etag: String?
    let modified: String?

    init(body: Data, etag: String?, modified: String?) {
        self.body = body
        checksum = UpdateDigest.sha256(body)
        self.etag = etag
        self.modified = modified
    }

    var intact: Bool {
        body.count <= GitHubLatestRelease.maxResponseBytes && UpdateDigest.sha256(body) == checksum
    }

    var hasValidator: Bool { etag != nil || modified != nil }
}

package protocol UpdateLookingUp: Sendable {
    func latest(cached: LatestResponse?, installed: UpdateVersion, architecture: UpdateArchitecture) async throws -> (LatestUpdate, LatestResponse)
}

package struct GitHubUpdateSource: UpdateLookingUp {
    private let transport: UpdateHTTP
    private let now: @Sendable () -> Date
    private let latestURL: URL
    private let releases: URL

    init(transport: UpdateHTTP = UpdateHTTP(), now: @escaping @Sendable () -> Date,
         latestURL: URL = GitHubLatestRelease.latestURL, releases: URL = GitHubLatestRelease.releasesURL) {
        self.transport = transport
        self.now = now
        self.latestURL = latestURL
        self.releases = releases
    }

    package func latest(cached: LatestResponse?, installed: UpdateVersion, architecture: UpdateArchitecture) async throws -> (LatestUpdate, LatestResponse) {
        let cached = cached.flatMap { representation in
            representation.intact && representation.hasValidator &&
                (try? GitHubLatestRelease.select(representation.body, installed: installed, architecture: architecture, releases: releases)) != nil
                ? representation : nil
        }
        let representation: LatestResponse
        if let response = try await request(cached: cached) {
            representation = response
        } else if let cached {
            representation = cached
        } else if let response = try await request(cached: nil) {
            representation = response
        } else {
            throw UpdateProblem.invalidRelease
        }
        return (try GitHubLatestRelease.select(representation.body, installed: installed, architecture: architecture, releases: releases), representation)
    }

    private func request(cached: LatestResponse?) async throws -> LatestResponse? {
        var request = URLRequest(url: latestURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("Fabric-Software-Updates", forHTTPHeaderField: "User-Agent")
        request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        request.setValue(cached?.etag, forHTTPHeaderField: "If-None-Match")
        request.setValue(cached?.modified, forHTTPHeaderField: "If-Modified-Since")
        let (http, body): (HTTPURLResponse, Data)
        do {
            (http, body) = try await transport.data(request, limit: GitHubLatestRelease.maxResponseBytes)
        } catch is UpdateHTTPError {
            throw UpdateProblem.invalidRelease
        } catch {
            try Task.checkCancellation()
            throw UpdateProblem.network
        }
        switch http.statusCode {
        case 304: return nil
        case 404: throw UpdateProblem.unavailable
        case 403, 429: throw Self.throttle(http, now: now()) ?? .unavailable
        case 200: break
        default: throw UpdateProblem.unavailable
        }
        guard http.mimeType?.lowercased() == "application/json" || http.mimeType?.lowercased() == "application/vnd.github+json"
        else { throw UpdateProblem.invalidRelease }
        return LatestResponse(body: body, etag: http.value(forHTTPHeaderField: "ETag"),
                              modified: http.value(forHTTPHeaderField: "Last-Modified"))
    }

    static func throttle(_ response: HTTPURLResponse, now: Date) -> UpdateProblem? {
        if let retry = response.value(forHTTPHeaderField: "Retry-After") {
            if let seconds = TimeInterval(retry), seconds.isFinite, seconds >= 0 {
                return .rateLimited(now.addingTimeInterval(seconds))
            }
            if let deadline = HTTPDate.parse(retry) {
                return .rateLimited(max(now, Date(timeIntervalSince1970: Double(deadline.milliseconds) / 1_000)))
            }
        }
        if response.value(forHTTPHeaderField: "X-RateLimit-Remaining") == "0",
           let header = response.value(forHTTPHeaderField: "X-RateLimit-Reset"),
           let seconds = TimeInterval(header), seconds.isFinite, seconds >= 0 {
            return .rateLimited(max(now, Date(timeIntervalSince1970: seconds)))
        }
        return response.statusCode == 429 ? .rateLimited(now.addingTimeInterval(60)) : nil
    }
}

enum UpdateDigest {
    static func sha256(_ bytes: Data) -> String { hex(SHA256.hash(data: bytes)) }

    static func hex(_ digest: SHA256.Digest) -> String {
        "sha256:" + digest.map { ($0 < 16 ? "0" : "") + String($0, radix: 16) }.joined()
    }
}

final class UpdateAssetRedirects: Sendable {
    private let count = Mutex(0)

    func allow(_ url: URL, original: URL) -> Bool {
        guard url.scheme == "https", url.port == nil, url.user == nil, url.password == nil,
              url.fragment == nil, url == original ||
                url.host == "release-assets.githubusercontent.com" || url.host == "objects.githubusercontent.com" else { return false }
        return count.withLock { value in
            value += 1
            return value <= 5
        }
    }
}
