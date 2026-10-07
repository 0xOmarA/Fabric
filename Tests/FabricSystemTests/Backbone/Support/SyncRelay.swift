import FabricJSON
import FabricTestHarness
import Foundation

/// A relay in front of the fault proxy that counts, per access token, the `/sync` requests carrying `since` whose
/// client is still connected (BB-A6, C12, C55).
///
/// The harness's fault proxy keeps a request's upstream exchange running after its client hung up (it never cancels
/// a handler), so a long poll a yielding owner cancelled at once still counts as in flight there for up to its 30 s.
/// The property backbone 3.3 asks for is about the clients: at no moment do two processes have a `since`-carrying
/// `/sync` open for one token. This relay (aiohttp, run with handler cancellation, so a client's disconnect ends its
/// request) counts exactly that and forwards everything else unchanged. The script is written into the run folder from
/// `SyncRelay.source`.
final class SyncRelay: Sendable {
    /// The address hosts use.
    let url: URL
    /// The relay process.
    private let channel: JSONLinePeer

    /// Starts a relay forwarding to `upstream`, logging into `folder`.
    static func start(upstream: URL, folder: URL) async throws -> SyncRelay {
        let script = folder.appending(path: "bb_sync_relay.py", directoryHint: .notDirectory)
        try Data(source.utf8).write(to: script)
        let process = try ManagedProcess.launch(
            ProcessSpec(
                name: "sync-relay", executable: HarnessEnvironment.current.python, arguments: [script.path(percentEncoded: false), upstream.absoluteString],
                environment: ["PYTHONUNBUFFERED": "1", "PYTHONDONTWRITEBYTECODE": "1", "TMPDIR": folder.path(percentEncoded: false)],
                logFile: folder.appending(path: "sync-relay.log", directoryHint: .notDirectory), input: .commands, output: .lines))
        let channel = JSONLinePeer(process: process)
        let listening = try await channel.waitForEvent(named: "listening", timeout: .seconds(15))
        let port = try listening.data.decode(Int.self, at: "port")
        guard let url = URL(string: "http://127.0.0.1:\(port)") else {
            throw HarnessFailure.malformed(what: "relay port", reason: String(port))
        }
        return SyncRelay(url: url, channel: channel)
    }

    /// A relay over a started process.
    private init(url: URL, channel: JSONLinePeer) {
        self.url = url
        self.channel = channel
    }

    /// The counts of `token`: the most `since`-carrying `/sync` requests open at once, and how many there were.
    func counts(of token: String) async throws -> RelayCounts {
        let result = try await channel.send("counts")
        let maximum = try result.member("max_in_flight")[JSONKey(token)]?.decode(Int.self) ?? 0
        let total = try result.member("total")[JSONKey(token)]?.decode(Int.self) ?? 0
        return RelayCounts(maxInFlight: maximum, total: total)
    }

    /// Stops the relay.
    func stop() async {
        await channel.stop()
    }

    /// The relay script.
    static let source = #"""
        """Counting relay: per access token, the /sync requests carrying since whose client is still connected."""

        import asyncio
        import json
        import sys

        import aiohttp
        from aiohttp import web

        DROPPED = {"host", "content-length", "transfer-encoding", "connection", "accept-encoding"}
        DROPPED_RESPONSE = {"content-length", "transfer-encoding", "connection", "content-encoding"}


        class Relay:
            def __init__(self, upstream):
                self.upstream = upstream.rstrip("/")
                self.in_flight = {}
                self.max_in_flight = {}
                self.total = {}
                self.session = None

            async def handle(self, request):
                authorization = request.headers.get("Authorization", "")
                token = authorization[7:] if authorization.startswith("Bearer ") else request.query.get("access_token", "")
                counted = request.path == "/_matrix/client/v3/sync" and "since" in request.query
                if counted:
                    self.in_flight[token] = self.in_flight.get(token, 0) + 1
                    self.total[token] = self.total.get(token, 0) + 1
                    self.max_in_flight[token] = max(self.max_in_flight.get(token, 0), self.in_flight[token])
                try:
                    body = await request.read()
                    headers = {k: v for k, v in request.headers.items() if k.lower() not in DROPPED}
                    headers["Accept-Encoding"] = "identity"
                    async with self.session.request(
                        request.method, self.upstream + request.path_qs, headers=headers, data=body or None
                    ) as response:
                        payload = await response.read()
                        forwarded = {k: v for k, v in response.headers.items() if k.lower() not in DROPPED_RESPONSE}
                        return web.Response(status=response.status, headers=forwarded, body=payload)
                finally:
                    if counted:
                        self.in_flight[token] -= 1


        def emit(message):
            sys.stdout.write(json.dumps(message) + "\n")
            sys.stdout.flush()


        async def main():
            relay = Relay(sys.argv[1])
            relay.session = aiohttp.ClientSession(timeout=aiohttp.ClientTimeout(total=None), auto_decompress=False)
            application = web.Application(client_max_size=1024**3)
            application.router.add_route("*", "/{tail:.*}", relay.handle)
            runner = web.AppRunner(application, handler_cancellation=True, access_log=None)
            await runner.setup()
            site = web.TCPSite(runner, "127.0.0.1", 0)
            await site.start()
            emit({"event": "listening", "data": {"port": site._server.sockets[0].getsockname()[1]}})
            loop = asyncio.get_running_loop()
            reader = asyncio.StreamReader()
            await loop.connect_read_pipe(lambda: asyncio.StreamReaderProtocol(reader), sys.stdin)
            while True:
                line = await reader.readline()
                if not line:
                    break
                command = json.loads(line)
                if command.get("cmd") == "counts":
                    emit({"id": command["id"], "ok": True, "result": {"max_in_flight": relay.max_in_flight, "total": relay.total}})
                else:
                    emit({"id": command.get("id"), "ok": False, "error": {"kind": "unknown_command", "message": str(command.get("cmd"))}})
            await runner.cleanup()
            await relay.session.close()


        asyncio.run(main())
        """#
}

/// The relay's counts for one token.
struct RelayCounts: Sendable, Equatable {
    /// The most `since`-carrying `/sync` requests open at once.
    let maxInFlight: Int
    /// How many there were.
    let total: Int
}
