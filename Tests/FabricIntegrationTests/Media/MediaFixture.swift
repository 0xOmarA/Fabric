import FabricAPI
import FabricAppRole
import FabricCore
import FabricJSON
import FabricMedia
import FabricNet
import FabricProtocol
import FabricTestDoubles
import FabricTestHarness
import FabricTestScratch
import FabricTestTime
import Foundation
import ImageIO

/// The media repository over the real coordinator, talking to tuwunel (legacy media off) through the fault
/// proxy, with its cache in a scratch folder or on a given volume and its clocks under the test's control.
struct MediaFixture: Sendable {
    /// The coordinator, server and proxy.
    let net: NetFixture
    /// The repository under test.
    let repository: MediaRepository
    /// Its disk cache.
    let cache: DiskMediaCache
    /// Its temporary plaintext area.
    let area: TemporaryPlaintextArea
    /// Its clocks.
    let clocks: TestTimeSource
    /// The scratch folder, deleted with the test's scratch scope.
    let scratch: URL

    /// Runs `body` with a repository whose cache lives in `cacheFolder` (a scratch folder when `nil`).
    static func with<Result: Sendable>(
        configuration: ServerConfiguration = .standard, cacheFolder: URL? = nil, body: @Sendable (MediaFixture) async throws -> Result
    ) async throws -> Result {
        try await NetFixture.with(configuration: configuration) { net in
            let scratch = try TestScratch.newFolder(named: "media-it")
            // The account's cache directory, which the owner makes at acquisition; the cache makes only `media/` in it.
            let accountCaches = (cacheFolder ?? scratch).appending(path: "Caches/\(net.account.rawValue)", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: accountCaches, withIntermediateDirectories: true)
            let cache = DiskMediaCache(directory: accountCaches.appending(path: "media", directoryHint: .isDirectory))
            let area = TemporaryPlaintextArea(root: scratch.appending(path: "tmp", directoryHint: .isDirectory), processID: 1)
            let clocks = TestTimeSource()
            let repository = MediaRepository(
                MediaDependencies(
                    scope: net.scope, homeserver: try ServerName(net.server.serverName), generation: .authenticated,
                    transfers: net.coordinator, meter: BoardDownloadMeter(board: net.coordinator.progress), cache: cache, decoded: DecodedImageCache(), gate: DecodeGate(),
                    outgoing: NothingStaged(), temporary: area, time: clocks.timeSource))
            let fixture = MediaFixture(net: net, repository: repository, cache: cache, area: area, clocks: clocks, scratch: scratch)
            return try await withThrowingTaskGroup(of: Void.self) { group in
                group.addTask { await repository.run(memoryPressure: MemoryPressureFeed.none()) }
                do {
                    let result = try await body(fixture)
                    group.cancelAll()
                    return result
                } catch {
                    group.cancelAll()
                    throw error
                }
            }
        }
    }

    /// Uploads `data` as alice directly to tuwunel with `contentType` and returns its content URI.
    func upload(_ data: Data, contentType: String) async throws -> MxcUri {
        let response = try await net.server.request(
            RawAdminRequest(method: .post, path: "/_matrix/media/v3/upload", upload: RawAdminRequest.Upload(data: data, contentType: contentType)),
            as: net.alice
        ).requiring(status: 200..<300, path: "upload")
        return try MxcUri(try response.document().root.decode(String.self, at: "content_uri"))
    }

    /// Starts a nio peer as a new user with the media commands of `Tests/Peers/media`.
    func startNio() async throws -> NioPeer {
        let bob = try await net.server.registerUser(prefix: "bob")
        return try await NioPeer.start(
            account: bob, homeserver: net.server.serverURL,
            extensions: [HarnessEnvironment.current.peersDirectory.appending(path: "media", directoryHint: .isDirectory)])
    }

    /// Has nio encrypt and upload `data` (one ciphertext byte flipped after hashing when `flip` names an
    /// offset) and returns the `EncryptedFile` nio would put in its event.
    func nioEncryptedUpload(_ nio: NioPeer, _ data: Data, flip: Int? = nil) async throws -> EncryptedFile {
        let file = scratch.appending(path: UUID().uuidString, directoryHint: .notDirectory)
        try data.write(to: file)
        let path = JSONValue.string(file.path(percentEncoded: false))
        let arguments: JSONValue =
            flip.map { ["path": path, "encrypt": .bool(true), "flip_byte": .number(JSONNumber($0))] } ?? ["path": path, "encrypt": .bool(true)]
        let result = try await nio.peer.send("ext_media_upload", arguments)
        return try EncryptedFile(json: try result.member("file"))
    }

    /// The first state of `subscription` that satisfies `predicate`.
    func firstState(of subscription: MediaSubscription, where predicate: (MediaFetchState) -> Bool) async -> MediaFetchState? {
        for await state in subscription.states where predicate(state) {
            return state
        }
        return nil
    }

    /// The proxy's log entries of media requests, once it has finished each of them.
    func mediaRequests() async throws -> [ProxyLogEntry] {
        try await net.proxy.finishedLog { $0.path.contains("/media/") }
    }
}

/// No staged uploads: this device sent nothing.
struct NothingStaged: OutgoingMediaReader {
    /// Nothing is staged.
    func stagedFile(for uri: MxcUri) async -> Knowledge<StagedCiphertext> {
        .confirmedAbsent
    }

    /// Never called.
    func markImported(_ uri: MxcUri) async {}
}

/// FixtureHTTP (ES 1.13.5): a folder served on 127.0.0.1 for tuwunel's URL previews and for the application service
/// a registered bridge names (`AppserviceSupport`), reporting every request it answers. A stray request (another
/// `Host` than `127.0.0.1:<port>`, or a Fetch-metadata header, as local processes probing new loopback ports send) is
/// answered 421 and reported apart, in `strays()`.
struct FixtureHTTP: Sendable {
    /// The server process.
    let process: ManagedProcess
    /// Its port.
    let port: Int

    /// Serves `folder` until `stop()`. The port is the server's first output line, waited for as an event (the line,
    /// the end of the output or a cancellation, never a time), as `TuwunelLauncher` waits for tuwunel's listening line.
    static func serve(_ folder: URL) async throws -> FixtureHTTP {
        let environment = HarnessEnvironment.current
        let process = try ManagedProcess.launch(
            ProcessSpec(
                name: "fixture-http", executable: environment.python,
                arguments: [environment.peersDirectory.appending(path: "media/fixture_http.py").path(percentEncoded: false), folder.path(percentEncoded: false)],
                environment: ["PYTHONUNBUFFERED": "1", "PYTHONDONTWRITEBYTECODE": "1"],
                logFile: folder.appending(path: "fixture-http.log"), input: .commands, output: .lines))
        let portLine = await PendingWaits.shared.awaiting("fixture-http to print its port") {
            await process.output.firstLine(where: { _ in true })
        }
        switch portLine {
        case .found(let line):
            return FixtureHTTP(process: process, port: try JSONDocument.parse(Array(line.utf8)).root.decode(Int.self, at: "port"))
        case .ended:
            let exit = await process.exited()
            throw HarnessFailure.processExited(name: process.name, exit: exit, logTail: process.logTail(lines: 40))
        case .cancelled:
            process.closeInput()
            _ = await process.exited()
            throw HarnessFailure.cancelled(what: "fixture-http to print its port")
        }
    }

    /// The URL of `name` on the server.
    func url(_ name: String) -> String {
        "http://127.0.0.1:\(port)/\(name)"
    }

    /// The server's base URL, which an application service registration names.
    var baseURL: URL {
        get throws {
            guard let url = URL(string: "http://127.0.0.1:\(port)") else {
                throw HarnessFailure.malformed(what: "fixture-http base URL", reason: "port \(port) does not form a URL")
            }
            return url
        }
    }

    /// The GET requests answered so far, in arrival order (the output lines after the port line that report one).
    func requests() throws -> [FixtureRequest] {
        try process.output.lines.dropFirst().compactMap { line in
            let root = try JSONDocument.parse(Array(line.utf8)).root
            guard let target = try? root.decode(String.self, at: "request") else {
                return nil
            }
            return FixtureRequest(target: target, authorization: try? root.member("authorization").string())
        }
    }

    /// The targets of the stray requests answered 421 so far, in arrival order.
    func strays() -> [String] {
        process.output.lines.dropFirst().compactMap { line in
            try? JSONDocument.parse(Array(line.utf8)).root.decode(String.self, at: "stray")
        }
    }

    /// Stops the server.
    func stop() async {
        process.closeInput()
        _ = await process.exited()
    }
}

/// One request FixtureHTTP answered.
struct FixtureRequest: Sendable, Equatable {
    /// The request target: the path with its query.
    let target: String
    /// The `Authorization` header, when the request carried one.
    let authorization: String?
}

/// Whether a state is ready.
func mediaIsReady(_ state: MediaFetchState) -> Bool {
    if case .ready = state { true } else { false }
}

/// Whether a state is failed.
func mediaFailed(_ state: MediaFetchState) -> Bool {
    if case .failed = state { true } else { false }
}

/// A PNG of `width` × `height` encoded by ImageIO from a generated BMP.
func generatedPNG(width: Int, height: Int) -> Data {
    let rowBytes = (width * 3 + 3) / 4 * 4
    let littleEndian = { (value: Int) -> [UInt8] in [0, 8, 16, 24].map { UInt8(truncatingIfNeeded: value >> $0) } }
    let header =
        Array("BM".utf8) + littleEndian(54 + rowBytes * height) + littleEndian(0) + littleEndian(54) + littleEndian(40)
        + littleEndian(width) + littleEndian(height) + [1, 0, 24, 0] + littleEndian(0) + littleEndian(rowBytes * height)
        + littleEndian(2_835) + littleEndian(2_835) + littleEndian(0) + littleEndian(0)
    let rows = (0..<height).flatMap { row in
        (0..<rowBytes).map { column in UInt8(truncatingIfNeeded: row &* 7 &+ column &* 3) }
    }
    guard let source = CGImageSourceCreateWithData(Data(header + rows) as CFData, nil),
        let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
    else {
        return Data()
    }
    let data = NSMutableData()
    guard let destination = CGImageDestinationCreateWithData(data as CFMutableData, "public.png" as CFString, 1, nil) else {
        return Data()
    }
    CGImageDestinationAddImage(destination, image, nil)
    return CGImageDestinationFinalize(destination) ? data as Data : Data()
}
