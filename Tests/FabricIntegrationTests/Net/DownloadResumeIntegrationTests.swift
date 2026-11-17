import FabricAPI
import FabricCore
import FabricNet
import FabricTestHarness
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// Resumable downloads (ES 1.3.8, Law 13; CR-W3-2): the real coordinator against tuwunel through the fault
/// proxy. tuwunel serves no ranges (E11), so the proxy's `serveRanges` answers them from the body tuwunel
/// served, which makes these tests a weaker oracle for range handling (ES 4.2); the bytes themselves are
/// tuwunel's, uploaded and compared without Fabric code.
@Suite(.scratchDirectory)
struct DownloadResumeIntegrationTests {
    /// A download cut off after the proxy sent 60% of its bytes leaves the bytes the client received beside
    /// the destination (a prefix of the file, at most the 60%); the next download into the same destination
    /// asks only for the rest (`Range` from the partial file's end, `If-Range` with the entity tag of the first
    /// answer), the proxy sends exactly those bytes with 206, and the installed file equals the uploaded one,
    /// with no partial file or record left.
    @Test
    func downloadInterruptedAtSixtyPercentResumesWithOnlyTheRemainingBytes() async throws {
        try await NetFixture.with { fixture in
            // Arrange
            let resume = try await ResumeScenario.make(fixture)
            try await fixture.proxy.addRule(resume.match, .serveRanges(RangeServing()))
            try await fixture.proxy.addRule(resume.match, .dropAfterBytes(ResumeScenario.cut), times: 1)

            // Act
            let first = await netOutcome { () throws(NetworkFailure) in try await resume.download(fixture) }
            let partialAfterFirst = try await resume.cutPartial(after: first, fixture: fixture)
            let second = await netOutcome { () throws(NetworkFailure) in try await resume.download(fixture) }
            let log = try await fixture.proxy.finishedLog { $0.path == resume.path }

            // Assert
            #expect(first.networkFailure == .connectivity(.lostAfterSend))
            #expect((1...ResumeScenario.cut).contains(partialAfterFirst.count))
            #expect(partialAfterFirst == resume.bytes.prefix(partialAfterFirst.count))
            #expect(second.networkFailure == nil)
            #expect((try? Data(contentsOf: resume.destination)) == resume.bytes)
            #expect(log.map(\.status) == [200, 206])
            #expect(log.map(\.bytesOut) == [ResumeScenario.cut, ResumeScenario.size - partialAfterFirst.count])
            #expect(log.map(\.range) == [nil, "bytes=\(partialAfterFirst.count)-"])
            #expect(log.last?.ifRange?.hasPrefix("\"") == true)
            #expect(try resume.leftovers() == [resume.destination.lastPathComponent])
        }
    }

    /// When the representation's validator changed between the interruption and the next request, the server
    /// answers the conditional range request with the whole body: the download writes it from the first byte
    /// (never splicing the new tail onto the old head) and installs exactly the server's bytes.
    @Test
    func changedValidatorRestartsTheDownloadFromTheFirstByte() async throws {
        try await NetFixture.with { fixture in
            // Arrange
            let resume = try await ResumeScenario.make(fixture)
            try await fixture.proxy.addRule(resume.match, .serveRanges(RangeServing(entityTag: "\"v1\"")), times: 1)
            try await fixture.proxy.addRule(resume.match, .dropAfterBytes(ResumeScenario.cut), times: 1)
            let first = await netOutcome { () throws(NetworkFailure) in try await resume.download(fixture) }
            let partialAfterFirst = try await resume.cutPartial(after: first, fixture: fixture)
            try await fixture.proxy.addRule(resume.match, .serveRanges(RangeServing(entityTag: "\"v2\"")))

            // Act
            let second = await netOutcome { () throws(NetworkFailure) in try await resume.download(fixture) }
            let log = try await fixture.proxy.finishedLog { $0.path == resume.path }

            // Assert
            #expect(first.networkFailure == .connectivity(.lostAfterSend))
            #expect(second.networkFailure == nil)
            #expect((try? Data(contentsOf: resume.destination)) == resume.bytes)
            #expect(log.map(\.status) == [200, 200])
            #expect(log.map(\.bytesOut) == [ResumeScenario.cut, ResumeScenario.size])
            #expect(log.last?.range == "bytes=\(partialAfterFirst.count)-")
            #expect(log.last?.ifRange == "\"v1\"")
            #expect(try resume.leftovers() == [resume.destination.lastPathComponent])
        }
    }

    /// A 206 whose `Content-Range` does not start where the partial file ends is never appended: the download
    /// asks once more for the whole body without `Range` and installs exactly the server's bytes.
    @Test
    func rangeAnsweredFromAnotherOffsetIsNeverSplicedAndRestartsWhole() async throws {
        try await NetFixture.with { fixture in
            // Arrange
            let resume = try await ResumeScenario.make(fixture)
            try await fixture.proxy.addRule(resume.match, .serveRanges(RangeServing()), times: 1)
            try await fixture.proxy.addRule(resume.match, .dropAfterBytes(ResumeScenario.cut), times: 1)
            let first = await netOutcome { () throws(NetworkFailure) in try await resume.download(fixture) }
            let partialAfterFirst = try await resume.cutPartial(after: first, fixture: fixture)
            try await fixture.proxy.addRule(resume.match, .serveRanges(RangeServing(misreportedStart: 1_000)), times: 1)

            // Act
            let second = await netOutcome { () throws(NetworkFailure) in try await resume.download(fixture) }
            let log = try await fixture.proxy.finishedLog { $0.path == resume.path }

            // Assert
            #expect(first.networkFailure == .connectivity(.lostAfterSend))
            #expect(second.networkFailure == nil)
            #expect((try? Data(contentsOf: resume.destination)) == resume.bytes)
            #expect(log.map(\.status) == [200, 206, 200])
            #expect(log.map(\.range) == [nil, "bytes=\(partialAfterFirst.count)-", nil])
            #expect(try resume.leftovers() == [resume.destination.lastPathComponent])
        }
    }

    /// tuwunel itself offers no ranges: the bytes of an interrupted download are not kept (nothing could make
    /// a continuation safe), and the next download asks for the whole body again.
    @Test
    func interruptedDownloadFromServerWithoutRangesRestartsWhole() async throws {
        try await NetFixture.with { fixture in
            // Arrange
            let resume = try await ResumeScenario.make(fixture)
            try await fixture.proxy.addRule(resume.match, .dropAfterBytes(ResumeScenario.cut), times: 1)

            // Act
            let first = await netOutcome { () throws(NetworkFailure) in try await resume.download(fixture) }
            let leftoversAfterFirst = try resume.leftovers()
            let second = await netOutcome { () throws(NetworkFailure) in try await resume.download(fixture) }
            let log = try await fixture.proxy.finishedLog { $0.path == resume.path }

            // Assert
            #expect(first.networkFailure == .connectivity(.lostAfterSend))
            #expect(leftoversAfterFirst.isEmpty)
            #expect(second.networkFailure == nil)
            #expect((try? Data(contentsOf: resume.destination)) == resume.bytes)
            #expect(log.map(\.range) == [nil, nil])
            #expect(log.map(\.bytesOut) == [ResumeScenario.cut, ResumeScenario.size])
        }
    }
}

/// One uploaded file and the destination its downloads go to.
private struct ResumeScenario: Sendable {
    /// The file's size.
    static let size = 1_000_000
    /// Where the proxy cuts the first download: 60% of the file.
    static let cut = 600_000

    /// The uploaded bytes.
    let bytes: Data
    /// Its content URI.
    let uri: MxcUri
    /// The download request path the proxy sees.
    let path: String
    /// The destination file.
    let destination: URL

    /// Uploads a file of `size` patterned bytes directly to tuwunel and picks a fresh destination.
    static func make(_ fixture: NetFixture) async throws -> ResumeScenario {
        let bytes = Data((0..<size).map { UInt8(truncatingIfNeeded: $0 &* 7 &+ $0 / 251) })
        let uri = try await fixture.upload(bytes)
        let directory = try TestScratch.newFolder(named: "resume")
        return ResumeScenario(
            bytes: bytes, uri: uri, path: "/_matrix/client/v1/media/download/\(uri.server.rawValue)/\(uri.mediaId)",
            destination: directory.appending(path: "media.bin", directoryHint: .notDirectory))
    }

    /// Matches the download's requests.
    var match: ProxyMatch {
        .exactPath(path, method: .get)
    }

    /// Downloads the file into the destination.
    func download(_ fixture: NetFixture) async throws(NetworkFailure) -> DownloadReceipt {
        try await fixture.coordinator.download(
            DownloadRequest(
                scope: fixture.scope, download: MediaLocator(generation: .authenticated).download(uri, name: .serverChoice),
                options: fixture.options(.visible)),
            into: DownloadTarget(destination: destination), progress: TransferID(owner: "resume-test", part: .original))
    }

    /// The bytes the first download, cut by the proxy, left beside the destination. When that download did not end at the
    /// cut (the proxy's first answer was not the cut 200: the server refused or failed it, as a loaded Mac can make it),
    /// throws `ResumeSetupFailure.notCut` with the download's outcome and the proxy's answers, so the test names the setup
    /// that did not happen instead of failing on a missing file; a cut answer that left no file throws `noPartial`.
    func cutPartial(after first: Result<DownloadReceipt, NetworkFailure>, fixture: NetFixture) async throws -> Data {
        let answers = try await fixture.proxy.finishedLog { $0.path == path }
        guard let cut = answers.first, cut.status == 200, cut.faults.contains("drop_after_bytes") else {
            throw ResumeSetupFailure.notCut(
                outcome: "\(first)", answers: answers.map { "\($0.status.map(String.init) ?? "no status") \($0.faults) \($0.bytesOut) bytes" })
        }
        do {
            return try partialBytes()
        } catch {
            throw ResumeSetupFailure.noPartial(outcome: "\(first)", sent: cut.bytesOut)
        }
    }

    /// The bytes of the partial file beside the destination.
    func partialBytes() throws -> Data {
        try Data(contentsOf: destination.deletingLastPathComponent().appending(path: ".media.bin.download"))
    }

    /// The names in the destination's folder.
    func leftovers() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: destination.deletingLastPathComponent().path(percentEncoded: false)).sorted()
    }
}

/// Why a resume scenario could not be set up.
private enum ResumeSetupFailure: Error, CustomStringConvertible {
    /// The first download never reached the proxy's cut: what it ended with and every answer the proxy gave its path.
    case notCut(outcome: String, answers: [String])
    /// The proxy cut the first download after `sent` bytes, yet no partial file lay beside the destination.
    case noPartial(outcome: String, sent: Int)

    /// What went wrong.
    var description: String {
        switch self {
        case .notCut(let outcome, let answers):
            "the first download did not end at the proxy's cut, so there was nothing to resume: it ended \(outcome); the proxy answered \(answers)"
        case .noPartial(let outcome, let sent):
            "the proxy cut the first download after \(sent) bytes and it ended \(outcome), yet no partial file was kept"
        }
    }
}
