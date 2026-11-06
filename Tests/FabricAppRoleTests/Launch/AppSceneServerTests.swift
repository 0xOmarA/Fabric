import FabricAPI
import FabricAccount
import FabricCore
import FabricE2EE
import FabricNet
import FabricStore
import FabricTestScratchTesting
import Foundation
import Testing

/// What the held wire's own server answers for the account's owner (ES 1.13.5, CR-W13-91): it keeps the identity gate's
/// rollback marker as account data, a read answering what the last write to its path stored, so a launch's gate reads
/// back the marker it wrote, confirms the store and lets the device's key upload go out once.
@MainActor
@Suite(.scratchDirectory)
struct AppSceneServerTests {
    /// A launch on the held wire with nothing else scripted confirms the identity gate through the scene's server: the
    /// marker is read (absent), written once and read back showing the write, and the opened gate lets exactly one key
    /// upload out. A server that kept answering the read-back absent would make the gate merge again round after round
    /// and fail, and no key upload would ever leave.
    @Test func heldWireLaunchConfirmsTheIdentityGateAndUploadsKeysOnce() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        await open.waitUntilOwned()
        let transport = open.scene.transport

        // Act
        let ended = await open.scene.rest()
        let gate = try await open.scene.read(open.account.key) { snapshot throws(StoreFailure) -> IdentityGateState? in
            guard case .bound(let binding) = try IdentityBindingStore.binding(in: snapshot) else {
                return nil
            }
            return binding.gate
        }
        let markerReads = transport.paths(.get, prefix: AppScene.rollbackMarkerPrefix).count
        let markerWrites = transport.paths(.put, prefix: AppScene.rollbackMarkerPrefix).count
        let keyUploads = transport.count(.post, Self.keyUploadPath)
        await open.close()

        // Assert
        #expect(ended == .resting)
        #expect(gate == .confirmed)
        #expect(markerReads == 2)
        #expect(markerWrites == 1)
        #expect(keyUploads == 1)
    }

    /// Account data the held wire keeps answers as a server's does: a read before any write is `404 M_NOT_FOUND`, a
    /// write is taken with `200 {}`, and a read of its path answers the body the write stored, while another path under
    /// the same prefix is still not found.
    @Test func keptAccountDataReadAnswersTheLastWriteToItsPath() async throws {
        // Arrange
        let wake = WakeSignal()
        let transport = HeldTransport(wake: wake, waiter: SceneWaiter())
        transport.keepAccountData(.read, pathPrefix: Self.prefix)
        transport.keepAccountData(.write, pathPrefix: Self.prefix)
        let before = await Self.exchange(Self.request(.get, Self.prefix + "A"), on: transport, wake: wake)
        let written = await Self.exchange(Self.request(.put, Self.prefix + "A", body: #"{"v":1}"#), on: transport, wake: wake)

        // Act
        let readBack = await Self.exchange(Self.request(.get, Self.prefix + "A"), on: transport, wake: wake)
        let other = await Self.exchange(Self.request(.get, Self.prefix + "B"), on: transport, wake: wake)

        // Assert
        #expect(before == [Self.notFound])
        #expect(written == ["200 {}"])
        #expect(readBack == [#"200 {"v":1}"#])
        #expect(other == [Self.notFound])
    }

    /// What the wire stored outlives an answer the test scripts in between: while reads are refused they get the
    /// refusal, and once they are kept again a read answers the write taken before, as a server's data outlives its
    /// outage. A locked account's test refuses the marker and then takes it again this way.
    @Test func keptAccountDataOutlivesARefusalScriptedInBetween() async throws {
        // Arrange
        let wake = WakeSignal()
        let transport = HeldTransport(wake: wake, waiter: SceneWaiter())
        transport.keepAccountData(.read, pathPrefix: Self.prefix)
        transport.keepAccountData(.write, pathPrefix: Self.prefix)
        _ = await Self.exchange(Self.request(.put, Self.prefix + "A", body: #"{"v":2}"#), on: transport, wake: wake)
        transport.answer(.get, pathPrefix: Self.prefix, status: 503, body: SceneAnswer.unavailableBody)
        let refused = await Self.exchange(Self.request(.get, Self.prefix + "A"), on: transport, wake: wake)

        // Act
        transport.keepAccountData(.read, pathPrefix: Self.prefix)
        let readBack = await Self.exchange(Self.request(.get, Self.prefix + "A"), on: transport, wake: wake)

        // Assert
        #expect(refused == ["503 \(SceneAnswer.unavailableBody)"])
        #expect(readBack == [#"200 {"v":2}"#])
    }

    /// A write whose answer the test loses never reaches the data the wire keeps: the write ends failed, with no answer,
    /// and a read of its path is still not found.
    @Test func keptAccountDataWriteWhoseAnswerIsLostStoresNothing() async throws {
        // Arrange
        let wake = WakeSignal()
        let transport = HeldTransport(wake: wake, waiter: SceneWaiter())
        transport.keepAccountData(.read, pathPrefix: Self.prefix)
        transport.keepAccountData(.write, pathPrefix: Self.prefix)
        transport.loseAnswers(.put, Self.prefix + "A", times: 1)
        let lost = RecordedExchange(wake: wake)

        // Act
        _ = transport.start(Self.request(.put, Self.prefix + "A", body: #"{"v":3}"#), observer: lost)
        await lost.untilFinished()
        let readBack = await Self.exchange(Self.request(.get, Self.prefix + "A"), on: transport, wake: wake)

        // Assert
        #expect(lost.completions == ["failed"])
        #expect(lost.answers.isEmpty)
        #expect(readBack == [Self.notFound])
    }

    /// The client API's key upload.
    static let keyUploadPath = "/_matrix/client/v3/keys/upload"

    /// The account data prefix the wire tests keep.
    static let prefix = "/_matrix/client/v3/user/@me:fabric.test/account_data/app.fabric.test."

    /// The wire's answer, as recorded, to a read of account data never written.
    static let notFound = #"404 {"errcode":"M_NOT_FOUND","error":"Account data not found"}"#

    /// Starts `request` on `transport` and returns its answers once it finished, each its status and body text.
    static func exchange(_ request: TransportRequest, on transport: HeldTransport, wake: WakeSignal) async -> [String] {
        let exchange = RecordedExchange(wake: wake)
        _ = transport.start(request, observer: exchange)
        await exchange.untilFinished()
        return exchange.answers
    }

    /// A `method` request of the scene's homeserver to `path` with the JSON text `body` (none when empty), with no
    /// credential.
    static func request(_ method: HTTPMethod, _ path: String, body: String = "") -> TransportRequest {
        TransportRequest(
            method: method, url: URL(string: "https://fabric.test\(path)") ?? URL(filePath: "/"), headers: [], authorization: .none,
            body: body.isEmpty ? .none : .bytes(Array(body.utf8)), session: .api, backstop: .none, destination: .memory)
    }
}
