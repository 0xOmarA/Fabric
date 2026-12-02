import FabricNet
@testable import FabricPlatform
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Synchronization
import Testing

@Suite(.serialized, .scratchDirectory)
struct SoftwareUpdateHTTPTests {
    @Test func latestUsesAnonymousValidatorsAndAnIntact304Cache() async throws {
        let body = try ReleaseFixture.response()
        UpdateHTTPFixture.set([
            .init(status: 200, headers: ["Content-Type": "application/json", "ETag": "\"stable\""], body: body),
            .init(status: 304),
        ])
        let first = try await latest()
        let cached = try await latest(first.1)
        #expect(first.0 == cached.0)
        #expect(first.1 == cached.1)
        let sent = UpdateHTTPFixture.requests
        #expect(sent.map(\.url) == [GitHubLatestRelease.latestURL, GitHubLatestRelease.latestURL])
        #expect(sent[0].value(forHTTPHeaderField: "If-None-Match") == nil)
        #expect(sent[1].value(forHTTPHeaderField: "If-None-Match") == "\"stable\"")
        #expect(sent.allSatisfy { $0.value(forHTTPHeaderField: "Authorization") == nil && $0.value(forHTTPHeaderField: "Cookie") == nil })
    }

    @Test func a304WithoutACacheRetriesOnceAndNeverReturnsCurrent() async throws {
        UpdateHTTPFixture.set([.init(status: 304), .init(status: 304)])
        await #expect(throws: UpdateProblem.invalidRelease) { try await latest() }
        #expect(UpdateHTTPFixture.requests.count == 2)
    }

    @Test func latestDistinguishesThePublic404RateLimitAndInvalidBody() async throws {
        let now = UpdateTestClock().wall()
        UpdateHTTPFixture.set([
            .init(status: 404),
            .init(status: 429, headers: ["Retry-After": "600"]),
            .init(status: 403, headers: ["X-RateLimit-Remaining": "0",
                                         "X-RateLimit-Reset": String(Int(now.timeIntervalSince1970) + 900)]),
            .init(status: 200, headers: ["Content-Type": "text/html"], body: Data("Sign in to Wi-Fi".utf8)),
            .init(status: 503),
        ])
        await #expect(throws: UpdateProblem.unavailable) { try await latest() }
        await #expect(throws: UpdateProblem.rateLimited(now.addingTimeInterval(600))) { try await latest() }
        await #expect(throws: UpdateProblem.rateLimited(now.addingTimeInterval(900))) { try await latest() }
        await #expect(throws: UpdateProblem.invalidRelease) { try await latest() }
        await #expect(throws: UpdateProblem.unavailable) { try await latest() }
    }

    @Test func strongValidatorResumesAndVerifiesEntireDigest() async throws {
        let bytes = ReleaseFixture.bytes
        let root = try TestScratch.newFolder(named: "download").appending(path: "private")
        let offer = try #require(ReleaseFixture.select(ReleaseFixture.response()).offer)
        let download = UpdateDownload(transport: UpdateHTTPFixture.transport, clock: UpdateTestClock().clock)
        let split = 6
        UpdateHTTPFixture.set([
            .init(status: 206, headers: ["ETag": "\"asset\"", "Content-Range": "bytes \(split)-\(bytes.count - 1)/\(bytes.count)"],
                  body: Data(bytes.dropFirst(split))),
        ])
        try checkpoint(Data(bytes.prefix(split)), at: root, offer: offer, etag: "\"asset\"")
        let file = try await download.download(offer, into: root, manual: false) { _ in }
        #expect(try Data(contentsOf: file) == bytes)
        let resume = UpdateHTTPFixture.requests[0]
        #expect(resume.value(forHTTPHeaderField: "Range") == "bytes=\(split)-")
        #expect(resume.value(forHTTPHeaderField: "If-Range") == "\"asset\"")
    }

    @Test func a200AfterIfRangeRestartsAndWrongLengthOrDigestIsDiscarded() async throws {
        let bytes = ReleaseFixture.bytes
        let root = try TestScratch.newFolder(named: "download").appending(path: "private")
        let offer = try #require(ReleaseFixture.select(ReleaseFixture.response()).offer)
        let download = UpdateDownload(transport: UpdateHTTPFixture.transport, clock: UpdateTestClock().clock)
        UpdateHTTPFixture.set([
            .init(status: 200, headers: ["ETag": "\"new\""], body: bytes),
        ])
        try checkpoint(Data(bytes.prefix(6)), at: root, offer: offer, etag: "\"old\"")
        let file = try await download.download(offer, into: root, manual: false) { _ in }
        #expect(try Data(contentsOf: file) == bytes)
        #expect(UpdateHTTPFixture.requests[0].value(forHTTPHeaderField: "If-Range") == "\"old\"")

        try FileManager.default.removeItem(at: file)
        UpdateHTTPFixture.set([
            .init(status: 200, body: Data(bytes.dropFirst())),
            .init(status: 200, body: bytes + Data([1])),
            .init(status: 200, body: Data(repeating: 0, count: bytes.count)),
        ])
        for _ in 0..<3 {
            await #expect(throws: UpdateProblem.invalidDownload) { try await download.download(offer, into: root, manual: true) { _ in } }
            #expect(!FileManager.default.fileExists(atPath: file.path))
        }
    }

    @Test func disconnectedAssetKeepsTheInstalledCopyOutOfTheTransfer() async throws {
        let root = try TestScratch.newFolder(named: "download").appending(path: "private")
        let offer = try #require(ReleaseFixture.select(ReleaseFixture.response()).offer)
        let download = UpdateDownload(transport: UpdateHTTPFixture.transport, clock: UpdateTestClock().clock)
        UpdateHTTPFixture.set([.init(status: 200, headers: ["ETag": "\"strong\""], fail: true)])
        await #expect(throws: URLError.self) { try await download.download(offer, into: root, manual: false) { _ in } }
    }

    private func checkpoint(_ bytes: Data, at directory: URL, offer: UpdateOffer, etag: String) throws {
        // This is the persisted checkpoint left after a disconnection. URLProtocol can deliver a failure before
        // the transport sees buffered body bytes, so seed the exact prefix independently.
        try UpdateFiles.makePrivateDirectory(directory)
        let file = directory.appending(path: "installer.dmg")
        try bytes.write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        try UpdateFiles.write(PartialUpdate(identity: offer.identity, validator: etag, modified: UpdateTestClock().wall()),
                              to: directory.appending(path: "partial.json"))
    }

    private func latest(_ cached: LatestResponse? = nil) async throws -> (LatestUpdate, LatestResponse) {
        let clock = UpdateTestClock()
        return try await GitHubUpdateSource(transport: UpdateHTTPFixture.transport, now: clock.clock.wall)
            .latest(cached: cached, installed: ReleaseFixture.installed, architecture: .arm64)
    }
}

private final class UpdateHTTPFixture: URLProtocol, @unchecked Sendable {
    struct Reply: Sendable {
        let status: Int
        var headers: [String: String] = [:]
        var body = Data()
        var fail = false
    }

    private struct State {
        var replies: [Reply] = []
        var requests: [URLRequest] = []
    }

    private static let state = Mutex(State())

    static var transport: UpdateHTTP {
        UpdateHTTP {
            let config = UpdateHTTP.ephemeral()
            config.protocolClasses = [UpdateHTTPFixture.self]
            return config
        }
    }

    static func set(_ replies: [Reply]) { state.withLock { $0 = State(replies: replies) } }

    static var requests: [URLRequest] { state.withLock { $0.requests } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let reply = Self.state.withLock { state -> Reply? in
            state.requests.append(request)
            return state.replies.isEmpty ? nil : state.replies.removeFirst()
        }
        guard let reply, let url = request.url, let response = HTTPURLResponse(url: url, statusCode: reply.status,
                        httpVersion: "HTTP/1.1", headerFields: reply.headers) else {
            client?.urlProtocol(self, didFailWithError: URLError(.resourceUnavailable))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if !reply.body.isEmpty { client?.urlProtocol(self, didLoad: reply.body) }
        if reply.fail {
            client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost))
        } else {
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    override func stopLoading() {}
}
