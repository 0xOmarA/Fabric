import FabricAPI
import FabricCore
import FabricJSON
import FabricNet
import FabricTestServer
import FabricTestTime
import Foundation
import Synchronization

/// The corpus's servers (DESIGN.md 5.2): one `MemoryHomeserver` world per server name, `example.org` and `example.net`,
/// each with `ServerModel`'s stateful routes and the corpus's scripted routes (`DesignRoutes`), all on the scene's one
/// `ManualTimeSource`. Long polls park until a stimulus answers them (`parkUntilAnswered`), so moving the clock between
/// the corpus's events (two days of history) answers no `/sync` empty: Fabric's sync waits for the next event, as it
/// does on a quiet server, and the clock's moves cost nothing but the timers that are due.
///
/// Fabric reaches both through FabricNet's real request code over `DesignWire`, which sends each request to the world
/// its URL's host names.
final class DesignWorlds: Sendable {
    /// The server name of the account Fabric signs in as.
    static let home = "example.org"
    /// The other server.
    static let other = "example.net"

    /// The `example.org` world.
    let org: DesignWorld
    /// The `example.net` world.
    let net: DesignWorld

    /// Both worlds on `time`.
    init(time: ManualTimeSource) {
        org = DesignWorld(name: Self.home, time: time)
        net = DesignWorld(name: Self.other, time: time)
    }

    /// The world whose server name is `name`, if it is one of the two.
    func world(named name: String) -> DesignWorld? {
        switch name {
        case Self.home: org
        case Self.other: net
        default: nil
        }
    }

    /// Both worlds, `example.org` first.
    var all: [DesignWorld] { [org, net] }

    /// Shuts both servers down, so no request stays parked once the scene ends.
    func shutDown() {
        for world in all {
            world.server.shutDown()
        }
    }
}

/// One server of the corpus: its server, its stateful model and its scripted routes.
final class DesignWorld: Sendable {
    /// The server name (`example.org`).
    let name: String
    /// The server.
    let server: MemoryHomeserver
    /// The stateful routes.
    let model: ServerModel
    /// The scripted routes: discovery, login, and what the corpus scripts beyond the model.
    let routes: DesignRoutes

    /// A world called `name` on `time`, whose long polls park until a stimulus answers them.
    init(name: String, time: ManualTimeSource) {
        self.name = name
        server = MemoryHomeserver(time: time)
        model = ServerModel(server: server, serverName: name, registrationToken: Self.registrationToken, timelineLimit: 50)
        routes = DesignRoutes(server: server, model: model, serverName: name, registrationToken: Self.registrationToken)
        server.setLongPolls(.parkUntilAnswered)
    }

    /// The token the world's registration-token stage takes (row 21).
    static let registrationToken = "design-registration-token"

    /// The homeserver's base URL, `https://<name>`.
    var baseURL: String { "https://\(name)" }
}

/// Fabric's wire to the corpus's worlds: FabricNet's coordinator, request building and classification over the
/// in-process servers, as U-APP-SCENE's `SceneHomeserverWire` does for one server. A request goes to the world its URL's
/// host names; a host that is neither fails as an unreachable server does. The scene's wake is notified when a request
/// arrives and when its answer was handed to the process, so `settle` sees both.
///
/// An upload's body is a staged file the worlds take whole; while a world holds an upload, `reportSent(percent:)` tells
/// FabricNet that part of its body went out (`TransportObserver.transportSent(totalBytes:)`), as URL loading reports a
/// body's bytes leaving, so row 17's paced upload is a real count on the process's transfer board.
final class DesignWire: HTTPTransport {
    /// The external wait of a request in flight: FabricNet's exchange wait, one only an answer ends.
    nonisolated static let parkedExchange = "net.exchange"

    /// The worlds.
    private let worlds: DesignWorlds
    /// The scene's wake.
    private let wake: WakeSignal
    /// The uploads not answered yet, by their server ticket: each one's observer and body size.
    private let uploads = UploadsInFlight()

    /// A wire to `worlds` waking `wake` at each arrival and answer.
    init(worlds: DesignWorlds, wake: WakeSignal) {
        self.worlds = worlds
        self.wake = wake
    }

    /// Reports `percent` of the body of every upload not answered yet as sent; the totals reported, one per upload.
    func reportSent(percent: Int) -> [Int64] {
        let inFlight = uploads.all
        return inFlight.map { upload in
            let total = upload.size * Int64(percent) / 100
            upload.observer.transportSent(totalBytes: total)
            return total
        }
    }

    /// Hands the request to its world's server and reports the reply to `observer`; the handle withdraws it.
    func start(_ request: TransportRequest, observer: any TransportObserver) -> any TransportHandle {
        guard let world = request.url.host().flatMap(worlds.world(named:)) else {
            observer.transportFinished(.failed(.cannotFindHost, .notStarted))
            return DesignExchangeHandle(withdraw: {})
        }
        let server = world.server
        let ticket = server.issueTicket()
        let destination = request.destination
        let wake = wake
        let uploads = uploads
        if case .file(let staged) = request.body {
            uploads.start(ticket, UploadInFlight(observer: observer, size: Int64(staged.byteCount)))
        }
        server.receive(Self.serverRequest(request), ticket: ticket) { reply in
            uploads.end(ticket)
            Self.report(reply, destination: destination, to: observer)
            wake.notify()
        }
        wake.notify()
        return DesignExchangeHandle(withdraw: { server.withdraw(ticket) })
    }

    /// Nothing is pooled.
    func flushConnections() async {}

    /// The request as the server reads it.
    private static func serverRequest(_ request: TransportRequest) -> ServerRequest {
        let items = URLComponents(url: request.url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let body: ServerRequestBody =
            switch request.body {
            case .none: .empty
            case .bytes(let bytes): .bytes(bytes)
            case .file(let staged): .file(staged)
            }
        let caller: ServerCaller =
            switch request.authorization {
            case .bearer(let token): .bearer(token)
            case .identityBearer, .none: .anonymous
            }
        return ServerRequest(
            request.method, request.url.path(percentEncoded: true),
            query: items.map { QueryItem(name: $0.name, value: $0.value ?? "") }, body: body, caller: caller)
    }

    /// Reports `reply` to `observer` as a URL-loading exchange ends.
    private static func report(_ reply: ServerReply, destination: BodyDestination, to observer: any TransportObserver) {
        switch reply {
        case .answered(let response):
            observer.transportReceivedHead()
            if !response.body.isEmpty {
                observer.transportReceived(byteCount: response.body.count)
            }
            observer.transportFinished(completion(of: response, destination: destination))
        case .failed(.notConnected):
            observer.transportFinished(.failed(.notConnectedToInternet, .notStarted))
        case .failed(.connectionLost):
            observer.transportFinished(.failed(.networkConnectionLost, .started))
        case .failed(.timedOut):
            observer.transportFinished(.failed(.timedOut, .started))
        case .refused(.cancelled):
            observer.transportFinished(.cancelled(.started))
        case .refused(.callerDead):
            observer.transportFinished(.cancelled(.notStarted))
        }
    }

    /// The completion of an answer: a download's 2xx body written to its file, every other body in memory.
    private static func completion(of response: DeliveredAnswer, destination: BodyDestination) -> TransportCompletion {
        guard case .file(let plan) = destination else {
            return .response(TransportResponse(status: response.status, headers: response.headers, body: .memory(response.body)))
        }
        plan.head.record(ResponseHead(status: response.status, headers: response.headers))
        guard (200..<300).contains(response.status) else {
            return .response(TransportResponse(status: response.status, headers: response.headers, body: .memory(response.body)))
        }
        do {
            try Data(response.body).write(to: plan.url)
            return .response(
                TransportResponse(status: response.status, headers: response.headers, body: .source(try FileByteSource(url: plan.url))))
        } catch {
            return .failed(.destinationUnwritable, .started)
        }
    }
}

/// The uploads a wire's worlds have not answered yet, by server ticket.
private final class UploadsInFlight: Sendable {
    /// The uploads.
    private let state = Mutex<[ServerTicket: UploadInFlight]>([:])

    /// Records `upload`, sent under `ticket`.
    func start(_ ticket: ServerTicket, _ upload: UploadInFlight) {
        state.withLock { $0[ticket] = upload }
    }

    /// Forgets the upload of `ticket`, which was answered.
    func end(_ ticket: ServerTicket) {
        _ = state.withLock { $0.removeValue(forKey: ticket) }
    }

    /// Every upload not answered yet.
    var all: [UploadInFlight] {
        state.withLock { Array($0.values) }
    }
}

/// An upload a world has not answered yet: whom to tell of its body's progress, and its size.
private struct UploadInFlight: Sendable {
    /// FabricNet's exchange.
    let observer: any TransportObserver
    /// The body's size in bytes.
    let size: Int64
}

/// Withdraws one exchange's request from its world; harmless once the request was answered.
private struct DesignExchangeHandle: TransportHandle {
    /// Withdraws the request.
    let withdraw: @Sendable () -> Void

    /// Withdraws the request.
    func cancel() {
        withdraw()
    }
}
