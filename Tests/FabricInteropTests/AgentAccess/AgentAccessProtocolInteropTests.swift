import FabricJSON
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// Agent access's protocol interop (agent access 17.1, 18: AA-I1, AA-I2, AA-I3, AA-I13): an agent-role `FabricHost`
/// with `--agent-access fixtures`, no account and no Matrix server, reached through the shipped relay by the official
/// MCP Python SDK in both eras and by the MCP peer's raw lines (17.2). Every message the server writes, SDK and raw, is
/// validated against its own revision's official `schema.json`, and each test fails on any violation and on any
/// `"id": null`. With no account no client is approved, so each client's calls and reads are its first unapproved ones
/// (fewer than the unapproved bucket holds, so no refusal depends on a rate the manual clock would refill).
@Suite(.scratchDirectory)
struct AgentAccessProtocolInteropTests {
    /// The fixed stderr line of a 2025-06-18 session closed for an over-long line (agent access 3.7).
    private static let lineTooLong = "fabric-mcp: a message was longer than Fabric accepts; the session was closed.\n"
    /// A line one byte over the 5 MiB inbound bound (agent access 3.7).
    private static let overLong = RawLine.filler(5 * 1024 * 1024 + 1)
    /// A request whose string member holds bytes that are not UTF-8.
    private static let notUTF8 = RawLine.bytes(
        Array(#"{"jsonrpc":"2.0","id":90,"method":"tools/list","params":{"note":""#.utf8) + [0xFF, 0xFE] + Array(#""}}"#.utf8))
    /// The params of a `resources/read` naming a URI no template matches.
    private static let unknownResource = #""uri":"fabric://nothing""#
    /// The notifications nothing answers (agent access 3.6): a legacy client's roots change and a vendor's.
    private static let unansweredNotifications = ["notifications/roots/list_changed", "notifications/vendor.example/poke"]

    // MARK: AA-I1

    /// AA-I1: on a 2026-07-28, a 2025-11-25 and a 2025-06-18 session, each edge of 10.1 answers its code with its own id,
    /// or with no `id` member when none can be read, and never `"id": null`: a parse error, a request without a method,
    /// a batch, unknown methods, invalid params (a tool name that is not a string, a modern `_meta` without
    /// capabilities), an unknown prompt, an unknown resource (the unapproved client's first read answers `-31001`,
    /// 4.4 step 2; the per-era not-found codes come from the protocol-only host, whose handler knows no such URI),
    /// `resources/templates/list` read page by page and an invalid cursor, an over-long line and a line that is not
    /// UTF-8; raw notifications (a roots change, a vendor notification, and `notifications/initialized` on a modern
    /// connection that never sent `initialize`) get no answer at all. The session continues after each one, except that
    /// a 2025-06-18 session drops the id-less ones and is closed with its fixed stderr line by an over-long line.
    @Test func jsonRpcEdgesFollowTheSpec() async throws {
        // Arrange
        let host = try await FixtureAccessHost.start()
        let protocolHost = try await ProtocolOnlyHostProcess.start(executable: host.executable)
        let client = try await MCPClientPeer.start()

        // Act
        let modern = try await Self.modernEdges(on: try await RawWire.open(client, host.relay("edges-modern")))
        let legacy = try await Self.legacyEdges(on: try await RawWire.open(client, host.relay("edges-legacy")))
        let june = try await Self.juneEdges(on: try await RawWire.open(client, host.relay("edges-june")))
        var notFound: [Int64?] = []
        for version in ["2026-07-28", "2025-11-25", "2025-06-18"] {
            let wire = try await RawWire.open(
                client,
                RawServer(
                    executable: protocolHost.executable,
                    arguments: ["--mcp-relay", "--port", String(protocolHost.port), "--client-identity", "edges-\(version)"]))
            let read: JSONView
            if version == "2026-07-28" {
                read = try await wire.answer(RPCLines.modern(1, "resources/read", Self.unknownResource))
            } else {
                _ = try await wire.answer(RPCLines.initialize(1, version: version))
                read = try await wire.answer(RPCLines.legacy(2, "resources/read", Self.unknownResource))
            }
            notFound.append(RPCAnswer.code(read))
            _ = try await wire.end()
        }
        let report = try await client.schemaReport
        await client.stop()
        await protocolHost.stop()
        await host.stop()

        // Assert
        #expect(
            modern.answered == [
                Answered("tools/list", id: 1, code: nil), Answered("bad JSON", id: nil, code: -32_700),
                Answered("no method", id: 2, code: -32_600), Answered("batch", id: nil, code: -32_600),
                Answered("logging/setLevel", id: 3, code: -32_601), Answered("vendor method", id: 4, code: -32_601),
                Answered("tool name not a string", id: 5, code: -32_602), Answered("_meta without capabilities", id: 6, code: -32_602),
                Answered("unknown prompt", id: 7, code: -32_602), Answered("unknown resource", id: 8, code: -31_001),
                Answered("invalid cursor", id: 9, code: -32_602), Answered("over-long line", id: nil, code: -32_600),
                Answered("not UTF-8", id: nil, code: -32_700), Answered("tools/list after", id: 10, code: nil),
            ], "\(modern.answered)")
        #expect(
            legacy.answered == [
                Answered("initialize", id: 1, code: nil), Answered("bad JSON", id: nil, code: -32_700),
                Answered("no method", id: 2, code: -32_600), Answered("batch", id: nil, code: -32_600),
                Answered("logging/setLevel", id: 3, code: -32_601), Answered("tool name not a string", id: 4, code: -32_602),
                Answered("unknown prompt", id: 5, code: -32_602), Answered("unknown resource", id: 6, code: -31_001),
                Answered("invalid cursor", id: 7, code: -32_602), Answered("over-long line", id: nil, code: -32_600),
                Answered("not UTF-8", id: nil, code: -32_700), Answered("ping after", id: 8, code: nil),
            ], "\(legacy.answered)")
        #expect(
            june.answered == [
                Answered("initialize", id: 1, code: nil), Answered("ping after bad JSON", id: 2, code: nil),
                Answered("ping after batch", id: 3, code: nil), Answered("no method", id: 4, code: -32_600),
                Answered("logging/setLevel", id: 5, code: -32_601), Answered("tool name not a string", id: 6, code: -32_602),
                Answered("unknown prompt", id: 7, code: -32_602), Answered("unknown resource", id: 8, code: -31_001),
                Answered("invalid cursor", id: 9, code: -32_602), Answered("ping after not UTF-8", id: 10, code: nil),
                Answered("ping after notifications", id: 11, code: nil),
            ], "\(june.answered)")
        #expect(notFound == [-32_602, -32_002, -32_002])
        #expect(!modern.templates.isEmpty && Set(modern.templates).count == modern.templates.count)
        #expect(legacy.templates == modern.templates && june.templates == modern.templates)
        for ending in [modern.ending, legacy.ending, june.ending] {
            #expect(ending.answers.isEmpty, "\(ending.answers.map(RPCAnswer.text))")
        }
        #expect(modern.ending.status == 0 && modern.ending.stderr.isEmpty)
        #expect(legacy.ending.status == 0 && legacy.ending.stderr.isEmpty)
        #expect(june.ending.status == 69 && june.ending.stderr == Self.lineTooLong)
        #expect(report.nullIDs == 0)
        #expect(report.violations.isEmpty, "\(report.violations)")
    }

    /// The edges on a 2026-07-28 connection.
    private static func modernEdges(on wire: RawWire) async throws -> EdgeRun {
        var answered = [Answered("tools/list", try await wire.answer(RPCLines.modern(1, "tools/list")))]
        answered.append(Answered("bad JSON", try await wire.answer("{bad json")))
        answered.append(Answered("no method", try await wire.answer(#"{"jsonrpc":"2.0","id":2}"#)))
        answered.append(Answered("batch", try await wire.answer("[" + RPCLines.modern(80, "tools/list") + "]")))
        answered.append(Answered("logging/setLevel", try await wire.answer(RPCLines.modern(3, "logging/setLevel", #""level":"info""#))))
        answered.append(Answered("vendor method", try await wire.answer(RPCLines.modern(4, "vendor.example/frobnicate"))))
        answered.append(Answered("tool name not a string", try await wire.answer(RPCLines.modern(5, "tools/call", #""name":5"#))))
        answered.append(
            Answered("_meta without capabilities", try await wire.answer(RPCLines.modern(6, "tools/list", capabilities: false))))
        answered.append(Answered("unknown prompt", try await wire.answer(RPCLines.modern(7, "prompts/get", #""name":"nothing""#))))
        answered.append(
            Answered("unknown resource", try await wire.answer(RPCLines.modern(8, "resources/read", unknownResource))))
        let templates = try await templatePages(on: wire) { id, params in RPCLines.modern(id, "resources/templates/list", params) }
        answered.append(
            Answered("invalid cursor", try await wire.answer(RPCLines.modern(9, "resources/templates/list", #""cursor":"bogus""#))))
        answered.append(Answered("over-long line", try await wire.answer(overLong)))
        answered.append(Answered("not UTF-8", try await wire.answer(notUTF8)))
        for method in unansweredNotifications + ["notifications/initialized"] {
            _ = try await wire.unanswered(.text(RPCLines.notification(method)))
        }
        answered.append(Answered("tools/list after", try await wire.answer(RPCLines.modern(10, "tools/list"))))
        return EdgeRun(answered: answered, templates: templates, ending: try await wire.end())
    }

    /// The edges on a 2025-11-25 connection.
    private static func legacyEdges(on wire: RawWire) async throws -> EdgeRun {
        var answered = [Answered("initialize", try await wire.answer(RPCLines.initialize(1, version: "2025-11-25")))]
        _ = try await wire.unanswered(.text(RPCLines.notification("notifications/initialized")))
        answered.append(Answered("bad JSON", try await wire.answer("{bad json")))
        answered.append(Answered("no method", try await wire.answer(#"{"jsonrpc":"2.0","id":2}"#)))
        answered.append(Answered("batch", try await wire.answer("[" + RPCLines.legacy(80, "tools/list") + "]")))
        answered.append(Answered("logging/setLevel", try await wire.answer(RPCLines.legacy(3, "logging/setLevel", #""level":"info""#))))
        answered.append(Answered("tool name not a string", try await wire.answer(RPCLines.legacy(4, "tools/call", #""name":5"#))))
        answered.append(Answered("unknown prompt", try await wire.answer(RPCLines.legacy(5, "prompts/get", #""name":"nothing""#))))
        answered.append(
            Answered("unknown resource", try await wire.answer(RPCLines.legacy(6, "resources/read", unknownResource))))
        let templates = try await templatePages(on: wire) { id, params in RPCLines.legacy(id, "resources/templates/list", params) }
        answered.append(
            Answered("invalid cursor", try await wire.answer(RPCLines.legacy(7, "resources/templates/list", #""cursor":"bogus""#))))
        answered.append(Answered("over-long line", try await wire.answer(overLong)))
        answered.append(Answered("not UTF-8", try await wire.answer(notUTF8)))
        for method in unansweredNotifications {
            _ = try await wire.unanswered(.text(RPCLines.notification(method)))
        }
        answered.append(Answered("ping after", try await wire.answer(RPCLines.legacy(8, "ping"))))
        return EdgeRun(answered: answered, templates: templates, ending: try await wire.end())
    }

    /// The edges on a 2025-06-18 connection, which drops what it cannot answer with an id; the over-long line comes
    /// last, since it closes the session, and its read waits for the relay's exit.
    private static func juneEdges(on wire: RawWire) async throws -> EdgeRun {
        var answered = [Answered("initialize", try await wire.answer(RPCLines.initialize(1, version: "2025-06-18")))]
        _ = try await wire.unanswered(.text(RPCLines.notification("notifications/initialized")))
        _ = try await wire.unanswered(.text("{bad json"))
        answered.append(Answered("ping after bad JSON", try await wire.answer(RPCLines.legacy(2, "ping"))))
        _ = try await wire.unanswered(.text("[" + RPCLines.legacy(80, "tools/list") + "]"))
        answered.append(Answered("ping after batch", try await wire.answer(RPCLines.legacy(3, "ping"))))
        answered.append(Answered("no method", try await wire.answer(#"{"jsonrpc":"2.0","id":4}"#)))
        answered.append(Answered("logging/setLevel", try await wire.answer(RPCLines.legacy(5, "logging/setLevel", #""level":"info""#))))
        answered.append(Answered("tool name not a string", try await wire.answer(RPCLines.legacy(6, "tools/call", #""name":5"#))))
        answered.append(Answered("unknown prompt", try await wire.answer(RPCLines.legacy(7, "prompts/get", #""name":"nothing""#))))
        answered.append(Answered("unknown resource", try await wire.answer(RPCLines.legacy(8, "resources/read", unknownResource))))
        let templates = try await templatePages(on: wire) { id, params in RPCLines.legacy(id, "resources/templates/list", params) }
        answered.append(Answered("invalid cursor", try await wire.answer(RPCLines.legacy(9, "resources/templates/list", #""cursor":"bogus""#))))
        _ = try await wire.unanswered(notUTF8)
        answered.append(Answered("ping after not UTF-8", try await wire.answer(RPCLines.legacy(10, "ping"))))
        for method in unansweredNotifications {
            _ = try await wire.unanswered(.text(RPCLines.notification(method)))
        }
        answered.append(Answered("ping after notifications", try await wire.answer(RPCLines.legacy(11, "ping"))))
        // The session's close ends the relay, so reading for an answer ends at its exit and never races the end of stdin.
        let closing = try await wire.client.rawLine(overLong, answers: 1)
        answered += closing.answers.map { Answered("answer to the over-long line", $0) }
        return EdgeRun(answered: answered, templates: templates, ending: try await wire.end())
    }

    /// Every template of `resources/templates/list`, read page by page through `nextCursor` (ids from 100); a page that
    /// is not a result fails the test.
    private static func templatePages(on wire: RawWire, _ request: (Int, String) -> String) async throws -> [String] {
        var templates: [String] = []
        var cursor: String?
        var id = 100
        repeat {
            let page = try await wire.answer(request(id, cursor.map { #""cursor":"\#($0)""# } ?? ""))
            let result = try page.member("result")
            templates += try result.member("resourceTemplates").elements().map { try $0.decode(String.self, at: "uriTemplate") }
            cursor = try result.decodeIfPresent(String.self, at: "nextCursor")
            id += 1
        } while cursor != nil && id < 150
        return templates
    }

    // MARK: AA-I2

    /// AA-I2: through the SDK, `auto` lands on 2026-07-28 and the handshake works at 2025-11-25 and 2025-06-18; against
    /// the paused host, the SDK's `server/discover` probe times out (the peer gives it a zero budget: the paused host
    /// cannot answer before the fallback continues it) and its fallback `initialize` gives a working legacy session on
    /// the same connection, the late discover answer harmless. Raw: a legacy request before any `initialize` is
    /// `-32600`; a modern request naming 2025-11-25 or an unknown version is `-32022` with `supported: ["2026-07-28"]`
    /// and the version requested; discover lists the three versions; `initialize` creates the legacy session whatever
    /// came before, an older version is answered at 2025-11-25, and a modern `_meta` request after it is served modern;
    /// a 2025-06-18 session never sees `icons` or an elicitation; a channel connection refuses discover with `-32601`
    /// and a modern `tools/list` and `tools/call` before `initialize` with `-32600`, lands on 2025-11-25 with the
    /// channel capability, serves legacy requests and refuses a modern one after `initialize` with `-32600`.
    @Test func eraNegotiation() async throws {
        // Arrange
        let host = try await FixtureAccessHost.start()
        let client = try await MCPClientPeer.start()

        // Act
        var versions: [String] = []
        var listed: [Int] = []
        for era in [MCPClientEra.auto, .legacy, .legacyJune] {
            versions.append(try await client.connect(host.sdkRelay("era-\(era.rawValue)"), era: era))
            listed.append(try await client.listTools().count)
            try await client.disconnect()
        }
        let paused = try await client.connect(host.sdkRelay("era-paused"), era: .auto, pausing: host.processIdentifier)
        let listedAfterFallback = try await client.listTools().count
        try await client.disconnect()

        let mixed = try await RawWire.open(client, host.relay("era-mixed"))
        let beforeInitialize = try await mixed.answer(RPCLines.legacy(1, "tools/list"))
        let namesHandshake = try await mixed.answer(RPCLines.modern(2, "tools/list", version: "2025-11-25"))
        let namesUnknown = try await mixed.answer(RPCLines.modern(3, "tools/list", version: "2099-01-01"))
        let discover = try await mixed.answer(RPCLines.modern(4, "server/discover"))
        let initialize = try await mixed.answer(RPCLines.initialize(5, version: "2025-11-25"))
        _ = try await mixed.unanswered(.text(RPCLines.notification("notifications/initialized")))
        let legacyList = try await mixed.answer(RPCLines.legacy(6, "tools/list"))
        let modernAfter = try await mixed.answer(RPCLines.modern(7, "tools/list"))
        let older = try await mixed.answer(RPCLines.initialize(8, version: "2024-11-05"))
        let mixedEnding = try await mixed.end()

        let june = try await RawWire.open(client, host.relay("era-june"))
        let juneInitialize = try await june.answer(RPCLines.initialize(1, version: "2025-06-18"))
        _ = try await june.unanswered(.text(RPCLines.notification("notifications/initialized")))
        let juneList = try await june.client.rawLine(.text(RPCLines.legacy(2, "tools/list")), answers: 1)
        let juneCall = try await june.client.rawLine(
            .text(RPCLines.legacy(3, "tools/call", #""name":"fixture_numbers","arguments":{}"#)), answers: 1)
        let juneEnding = try await june.end()

        let channel = try await RawWire.open(client, host.relay("era-channel", channel: true))
        let channelDiscover = try await channel.answer(RPCLines.modern(1, "server/discover"))
        let channelList = try await channel.answer(RPCLines.modern(2, "tools/list"))
        let channelCall = try await channel.answer(RPCLines.modern(3, "tools/call", #""name":"fixture_numbers","arguments":{}"#))
        let channelInitialize = try await channel.answer(RPCLines.initialize(4, version: "2025-11-25"))
        _ = try await channel.unanswered(.text(RPCLines.notification("notifications/initialized")))
        let channelLegacyList = try await channel.answer(RPCLines.legacy(5, "tools/list"))
        let channelModernAfter = try await channel.answer(RPCLines.modern(6, "tools/list"))
        let channelEnding = try await channel.end()

        let report = try await client.schemaReport
        await client.stop()
        await host.stop()

        // Assert
        #expect(versions == ["2026-07-28", "2025-11-25", "2025-06-18"])
        #expect(listed.allSatisfy { $0 > 0 } && Set(listed).count == 1, "\(listed)")
        #expect(paused == "2025-11-25")
        #expect(listedAfterFallback == listed.first)
        #expect(Answered("legacy before initialize", beforeInitialize) == Answered("legacy before initialize", id: 1, code: -32_600))
        for (answer, requested) in [(namesHandshake, "2025-11-25"), (namesUnknown, "2099-01-01")] {
            #expect(RPCAnswer.code(answer) == -32_022)
            #expect((try? answer.member("error").member("data").decode([String].self, at: "supported")) == ["2026-07-28"])
            #expect((try? answer.member("error").member("data").decode(String.self, at: "requested")) == requested)
        }
        #expect((try? discover.member("result").decode([String].self, at: "supportedVersions")) == ["2026-07-28", "2025-11-25", "2025-06-18"])
        #expect((try? initialize.member("result").decode(String.self, at: "protocolVersion")) == "2025-11-25")
        let page = Self.toolCount(modernAfter)
        #expect(page.map { $0 > 0 } == true)
        #expect(Self.toolCount(legacyList) == page && (try? legacyList.member("result"))?["resultType"] == nil)
        #expect((try? modernAfter.member("result").decode(String.self, at: "resultType")) == "complete")
        #expect((try? older.member("result").decode(String.self, at: "protocolVersion")) == "2025-11-25")
        #expect(mixedEnding.answers.isEmpty && mixedEnding.status == 0)

        #expect((try? juneInitialize.member("result").decode(String.self, at: "protocolVersion")) == "2025-06-18")
        let juneLines = [juneInitialize] + juneList.answers + juneList.notifications + juneCall.answers + juneCall.notifications
            + juneEnding.answers + juneEnding.notifications
        #expect(juneLines.allSatisfy { !RPCAnswer.text($0).contains(#""icons""#) })
        #expect(juneLines.allSatisfy { (try? $0.decode(String.self, at: "method")) != "elicitation/create" })
        #expect(Self.toolCount(try juneList.answer) == page)
        #expect(juneEnding.status == 0)

        #expect(Answered("discover", channelDiscover) == Answered("discover", id: 1, code: -32_601))
        #expect(Answered("modern list", channelList) == Answered("modern list", id: 2, code: -32_600))
        #expect(Answered("modern call", channelCall) == Answered("modern call", id: 3, code: -32_600))
        #expect((try? channelInitialize.member("result").decode(String.self, at: "protocolVersion")) == "2025-11-25")
        #expect((try? channelInitialize.member("result").member("capabilities").member("experimental"))?["claude/channel"] != nil)
        #expect(Self.toolCount(channelLegacyList) == page)
        #expect(Answered("modern after", channelModernAfter) == Answered("modern after", id: 6, code: -32_600))
        #expect(channelEnding.answers.isEmpty && channelEnding.status == 0)
        #expect(report.nullIDs == 0)
        #expect(report.violations.isEmpty, "\(report.violations)")
    }

    /// The number of tools on a `tools/list` result page, `nil` for an error.
    private static func toolCount(_ answer: JSONView) -> Int? {
        try? answer.member("result").member("tools").elements().count
    }

    // MARK: AA-I3

    /// AA-I3: the SDK in each era (`auto`, the 2025-11-25 and 2025-06-18 handshakes) lists every page of the whole
    /// catalog, fixtures included, the resources and the templates, and makes an unapproved call; every message of the
    /// run validates against its own revision's `schema.json`, and every listed tool's input and output schema passes
    /// `Draft202012Validator.check_schema`.
    @Test func everyMessageValidatesAgainstTheOfficialSchema() async throws {
        // Arrange
        let host = try await FixtureAccessHost.start()
        let client = try await MCPClientPeer.start()

        // Act
        var versions: [String] = []
        var names: [[String]] = []
        var pages: [Int] = []
        var faults: [[String]] = []
        var schemasChecked: [Int] = []
        var refusals: [String] = []
        for era in [MCPClientEra.auto, .legacy, .legacyJune] {
            versions.append(try await client.connect(host.sdkRelay("schema-\(era.rawValue)"), era: era))
            let listing = try await client.listing()
            names.append(try listing.decode([String].self, at: "tools"))
            pages.append(try listing.decode(Int.self, at: "pages"))
            faults.append(try listing.member("schema_faults").elements().map(RPCAnswer.text))
            schemasChecked.append(try listing.decode(Int.self, at: "schemas_checked"))
            _ = try await client.peer.send("list_resources")
            _ = try await client.peer.send("list_resource_templates")
            let refused = try await client.callTool("fixture_numbers", arguments: [:])
            refusals.append((try? refused.member("content").elements().first?.decode(String.self, at: "text"))?.prefix(19).description ?? "")
            try await client.disconnect()
        }
        let report = try await client.schemaReport
        await client.stop()
        await host.stop()

        // Assert
        #expect(versions == ["2026-07-28", "2025-11-25", "2025-06-18"])
        #expect(names.allSatisfy { $0 == names.first } && Set(names.first ?? []).count == names.first?.count)
        #expect(names.first?.contains("fixture_numbers") == true && names.first?.contains("get_operation") == true)
        #expect(pages.allSatisfy { $0 > 1 }, "\(pages)")
        #expect(faults.allSatisfy { $0.isEmpty }, "\(faults)")
        #expect(zip(schemasChecked, names).allSatisfy { $0 > $1.count }, "\(schemasChecked)")
        #expect(refusals == Array(repeating: "client_not_approved", count: 3))
        #expect(report.checked >= pages.reduce(0) { $0 + $1 + 4 })
        #expect(report.nullIDs == 0)
        #expect(report.violations.isEmpty, "\(report.violations)")
    }

    // MARK: AA-I13

    /// AA-I13: the icon is in the `server/discover` result and the 2025-11-25 `initialize` result only; every other
    /// modern result (each list, a call) carries `serverInfo` in `_meta` without `icons`, legacy results carry no
    /// server info, and the 2025-06-18 `initialize` result has none. Read raw and, across the SDK's three handshakes,
    /// from the peer's per-method count of answers with an icon.
    @Test func serverInfoIconsOnlyInDiscovery() async throws {
        // Arrange
        let host = try await FixtureAccessHost.start()
        let client = try await MCPClientPeer.start()

        // Act
        let modern = try await RawWire.open(client, host.relay("icons-modern"))
        let discover = try await modern.answer(RPCLines.modern(1, "server/discover"))
        var modernInfos: [String: JSONView?] = [:]
        let requests = [
            ("tools/list", ""), ("resources/list", ""), ("resources/templates/list", ""), ("prompts/list", ""),
            ("tools/call", #""name":"fixture_numbers","arguments":{}"#),
        ]
        for (offset, (method, params)) in requests.enumerated() {
            modernInfos[method] = Self.modernInfo(try await modern.answer(RPCLines.modern(offset + 2, method, params)))
        }
        _ = try await modern.end()
        let legacy = try await RawWire.open(client, host.relay("icons-legacy"))
        let november = try await legacy.answer(RPCLines.initialize(1, version: "2025-11-25"))
        _ = try await legacy.unanswered(.text(RPCLines.notification("notifications/initialized")))
        let legacyList = try await legacy.answer(RPCLines.legacy(2, "tools/list"))
        let modernAfter = try await legacy.answer(RPCLines.modern(3, "tools/list"))
        _ = try await legacy.end()
        let june = try await RawWire.open(client, host.relay("icons-june"))
        let juneInitialize = try await june.answer(RPCLines.initialize(1, version: "2025-06-18"))
        _ = try await june.end()
        for era in [MCPClientEra.auto, .legacy, .legacyJune] {
            try await client.connect(host.sdkRelay("icons-sdk-\(era.rawValue)"), era: era)
            _ = try await client.listTools()
            try await client.disconnect()
        }
        let report = try await client.schemaReport
        await client.stop()
        await host.stop()

        // Assert
        let icons = try? Self.modernInfo(discover)?.member("icons").elements()
        #expect(icons?.count == 1)
        #expect(icons?.first.flatMap { try? $0.decode(String.self, at: "src") }?.hasPrefix("data:image/png;base64,") == true)
        #expect(icons?.first.flatMap { try? $0.decode(String.self, at: "mimeType") } == "image/png")
        #expect(modernInfos.count == requests.count)
        for (method, info) in modernInfos {
            #expect(info.flatMap { try? $0.decode(String.self, at: "name") } == "fabric", "\(method)")
            #expect(info.flatMap { try? $0.decode(String.self, at: "title") } == "Fabric", "\(method)")
            #expect(info != nil && info?["icons"] == nil, "\(method)")
        }
        #expect((try? november.member("result").member("serverInfo").member("icons").elements().count) == 1)
        #expect(Self.modernInfo(legacyList) == nil && (try? legacyList.member("result"))?["serverInfo"] == nil)
        #expect(Self.modernInfo(modernAfter) != nil && Self.modernInfo(modernAfter)?["icons"] == nil)
        #expect((try? juneInitialize.member("result").member("serverInfo")) != nil)
        #expect((try? juneInitialize.member("result").member("serverInfo"))?["icons"] == nil)
        #expect(report.icons == ["server/discover": 2, "initialize": 2])
        #expect(report.nullIDs == 0)
        #expect(report.violations.isEmpty, "\(report.violations)")
    }

    /// A modern result's `_meta["io.modelcontextprotocol/serverInfo"]`, `nil` when it has none.
    private static func modernInfo(_ answer: JSONView) -> JSONView? {
        (try? answer.member("result"))?["_meta"]?["io.modelcontextprotocol/serverInfo"]
    }
}

/// One raw session's edges: the answers in order, the templates read page by page, and how it ended.
private struct EdgeRun {
    /// The answers, labelled.
    let answered: [Answered]
    /// Every `uriTemplate` over every page.
    let templates: [String]
    /// The end of the connection.
    let ending: RawEnding
}
