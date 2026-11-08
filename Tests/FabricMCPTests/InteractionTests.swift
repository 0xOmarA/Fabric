import FabricJSON
import FabricMCP
import FabricMCPRelay
import Foundation
import Testing

extension FabricMCPSuite {
    /// AA-T6, protocol part: MRTR and legacy `elicitation/create` drive the same handler call, and every legacy
    /// message has exactly the members its revision's `schema.ts` lists (agent access 3.6, 7.4). The token binding and
    /// single use of AA-T6 belong to the dispatcher (W12.7c) and are tested there.
    @Suite struct InteractionTests {
        /// A handler that asks for a form and a URL the first time and answers with what it got the second time.
        private static func asking(_ modes: [ElicitationMode]) -> FakeHandler {
            FakeHandler { call in
                guard call.inputResponses.isEmpty else {
                    let summary = call.inputResponses.keys.sorted().joined(separator: ",")
                    return .complete(ToolResultBody(content: [.text(summary)], structured: nil, status: .success, meta: [:]))
                }
                let entries = modes.map { mode in
                    switch mode {
                    case .form:
                        InputRequestEntry(
                            key: "confirm",
                            request: .form(message: "Allow this?", requestedSchema: ["type": "object", "properties": ["ok": ["type": "boolean"]]]))
                    case .url:
                        InputRequestEntry(key: "open", request: .url(message: "Open Fabric.", url: "https://fabric.example/step", elicitationId: "step-1"))
                    }
                }
                return .inputRequired(InputRequests(entries: entries), state: SealedToken(text: "s1.state"))
            }
        }

        /// The same call in the modern era (MRTR) and on a 2025-11-25 session (two `elicitation/create` requests)
        /// reaches the handler twice with the same inputs: first none, then both answers by key and the echoed state.
        @Test func mrtrAndLegacyElicitationDriveTheSameHandlerCall() async throws {
            // Arrange
            let modernHandler = Self.asking([.form, .url])
            let legacyHandler = Self.asking([.form, .url])
            let both = #"{"elicitation":{"form":{},"url":{}}}"#

            // Act
            let modernLines = await withServer(RigClient(handler: modernHandler)) { client in
                client.send(modern("1", "tools/call", #""name":"alpha""#, capabilities: both))
                let first = await client.nextLine()
                client.send(modern(
                    "2", "tools/call",
                    #""name":"alpha","requestState":"s1.state","inputResponses":{"confirm":{"action":"accept","content":{"ok":true}},"open":{"action":"decline"}}"#,
                    capabilities: both))
                return [first, await client.nextLine()]
            }
            let legacyLines = await withServer(RigClient(handler: legacyHandler)) { client in
                client.send(initialize("1", revision: "2025-11-25", capabilities: both))
                _ = await client.nextLine()
                client.send(legacy("2", "tools/call", #"{"name":"alpha"}"#))
                let form = await client.nextLine()
                client.send(#"{"jsonrpc":"2.0","id":"fabric-e1","result":{"action":"accept","content":{"ok":true}}}"#)
                let url = await client.nextLine()
                client.send(#"{"jsonrpc":"2.0","id":"fabric-e2","result":{"action":"decline"}}"#)
                return [form, url, await client.nextLine()]
            }

            // Assert
            let required = try modernLines[0]?.json["result"]
            #expect(try required?["resultType"]?.string() == "input_required")
            #expect(keys(required?["inputRequests"]) == ["confirm", "open"])
            #expect(try required?["requestState"]?.string() == "s1.state")
            #expect(required?["inputRequests"]?["open"]?["params"]?["elicitationId"] == nil)
            #expect(try modernLines[1]?.json["result"]?["content"]?.elements().first?["text"]?.string() == "confirm,open")
            #expect(try legacyLines[0]?.json["method"]?.string() == "elicitation/create")
            #expect(try legacyLines[1]?.json["params"]?["elicitationId"]?.string() == "step-1")
            #expect(try legacyLines[2]?.json["result"]?["content"]?.elements().first?["text"]?.string() == "confirm,open")
            let modernCalls = modernHandler.recordedCalls.map { [$0.responseKeys.joined(separator: ","), $0.state ?? "-"] }
            let legacyCalls = legacyHandler.recordedCalls.map { [$0.responseKeys.joined(separator: ","), $0.state ?? "-"] }
            #expect(modernCalls == [["", "-"], ["confirm,open", "s1.state"]])
            #expect(legacyCalls == modernCalls)
            #expect(legacyHandler.recordedCalls.last?.actions == ["confirm": "accept", "open": "decline"])
        }

        /// Every `elicitation/create` Fabric sends has exactly the members of its revision's params type in the official
        /// `schema.ts` (all required ones, nothing undeclared): a 2025-06-18 form has no `mode`, a 2025-11-25 form and
        /// URL request have theirs. A 2025-06-18 session is never sent URL mode: the call answers `-32021`.
        @Test func legacyElicitationsHaveExactlyTheirRevisionsMembers() async throws {
            // Arrange
            let novemberForm = try SchemaTS.members(of: "ElicitRequestFormParams", revision: "2025-11-25")
            let novemberURL = try SchemaTS.members(of: "ElicitRequestURLParams", revision: "2025-11-25")
            let juneForm = try SchemaTS.inlineMembers(of: "ElicitRequest", member: "params", revision: "2025-06-18")
            let both = #"{"elicitation":{"form":{},"url":{}}}"#

            // Act
            let november = await withServer(RigClient(handler: Self.asking([.form, .url]))) { client in
                client.send(initialize("1", revision: "2025-11-25", capabilities: both))
                _ = await client.nextLine()
                client.send(legacy("2", "tools/call", #"{"name":"alpha"}"#))
                let form = await client.nextLine()
                client.send(#"{"jsonrpc":"2.0","id":"fabric-e1","result":{"action":"cancel"}}"#)
                let url = await client.nextLine()
                client.send(#"{"jsonrpc":"2.0","id":"fabric-e2","result":{"action":"cancel"}}"#)
                _ = await client.nextLine()
                return [form, url]
            }
            let june = await withServer(RigClient(handler: Self.asking([.form]))) { client in
                client.send(initialize("1", revision: "2025-06-18", capabilities: both))
                _ = await client.nextLine()
                client.send(legacy("2", "tools/call", #"{"name":"alpha"}"#))
                let form = await client.nextLine()
                client.send(#"{"jsonrpc":"2.0","id":"fabric-e1","result":{"action":"accept","content":{"ok":true}}}"#)
                return [form, await client.nextLine()]
            }
            let juneURL = await withServer(RigClient(handler: Self.asking([.url]))) { client in
                client.send(initialize("1", revision: "2025-06-18", capabilities: both))
                _ = await client.nextLine()
                client.send(legacy("2", "tools/call", #"{"name":"alpha"}"#))
                return await client.nextLine()
            }

            // Assert
            let novemberFormKeys = Set(keys(try november[0]?.json["params"]))
            let novemberURLKeys = Set(keys(try november[1]?.json["params"]))
            let juneFormKeys = Set(keys(try june[0]?.json["params"]))
            #expect(novemberFormKeys.isSubset(of: novemberForm.all) && novemberForm.required.isSubset(of: novemberFormKeys))
            #expect(novemberURLKeys.isSubset(of: novemberURL.all) && novemberURL.required.isSubset(of: novemberURLKeys))
            #expect(juneFormKeys.isSubset(of: juneForm.all) && juneForm.required.isSubset(of: juneFormKeys))
            #expect(!juneFormKeys.contains("mode"))
            #expect(novemberFormKeys.contains("mode") && novemberURLKeys.contains("elicitationId"))
            #expect(try june[1]?.json["result"]?["content"] != nil)
            #expect(try juneURL?.json["error"]?["code"]?.int64() == -32021)
        }

        /// The route follows each request's own declaration: on one modern connection a call declaring form
        /// elicitation gets MRTR, the next declaring none gets `-32021` (the handler's token fallback is W12.7c's), and
        /// a third declaring it again gets MRTR.
        @Test func interactionFollowsEachRequestsOwnCapabilities() async throws {
            // Arrange
            let handler = Self.asking([.form])

            // Act
            let lines = await withServer(RigClient(handler: handler)) { client in
                client.send(modern("1", "tools/call", #""name":"alpha""#, capabilities: #"{"elicitation":{"form":{}}}"#))
                let first = await client.nextLine()
                client.send(modern("2", "tools/call", #""name":"alpha""#))
                let second = await client.nextLine()
                client.send(modern("3", "tools/call", #""name":"alpha""#, capabilities: #"{"elicitation":{"form":{}}}"#))
                return [first, second, await client.nextLine()]
            }

            // Assert
            #expect(try lines[0]?.json["result"]?["resultType"]?.string() == "input_required")
            #expect(try lines[1]?.json["error"]?["code"]?.int64() == -32021)
            #expect(try lines[2]?.json["result"]?["resultType"]?.string() == "input_required")
            #expect(handler.recordedCalls.map(\.modes) == [[.form], [], [.form]])
        }
    }
}

/// Reads interface members from the official `schema.ts` of a pinned revision (`.tools/mcp-spec`), following
/// `extends` clauses: a third-party oracle for the member sets Fabric emits.
enum SchemaTS {
    /// Members and required members of an interface.
    struct Members {
        /// Every member, inherited ones included.
        let all: Set<String>
        /// Members without `?`.
        let required: Set<String>
    }

    /// Why the schema could not be read.
    enum Failure: Error {
        /// The pinned schema is missing.
        case missing(String)
        /// The interface is not in it.
        case noInterface(String)
    }

    /// The repository root.
    static let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    /// The members of `name` in `revision`.
    static func members(of name: String, revision: String) throws -> Members {
        let path = root.appending(path: ".tools/mcp-spec/\(revision)/schema.ts")
        guard let text = try? String(contentsOf: path, encoding: .utf8) else {
            throw Failure.missing(path.path(percentEncoded: false))
        }
        return try members(of: name, in: text.components(separatedBy: "\n"))
    }

    /// The members of an object type written inline as member `member` of interface `name` (2025-06-18 declares
    /// `ElicitRequest.params` so).
    static func inlineMembers(of name: String, member: String, revision: String) throws -> Members {
        let path = root.appending(path: ".tools/mcp-spec/\(revision)/schema.ts")
        guard let text = try? String(contentsOf: path, encoding: .utf8) else {
            throw Failure.missing(path.path(percentEncoded: false))
        }
        let lines = text.components(separatedBy: "\n")
        guard let start = lines.firstIndex(where: { $0.hasPrefix("export interface \(name) ") }),
            let open = lines[start...].firstIndex(where: { $0 == "  \(member): {" })
        else {
            throw Failure.noInterface(name)
        }
        var all: Set<String> = []
        var required: Set<String> = []
        var index = open + 1
        while index < lines.count, lines[index] != "  };" {
            let line = lines[index]
            index += 1
            guard line.hasPrefix("    "), !line.hasPrefix("     "), let colon = line.firstIndex(of: ":") else {
                continue
            }
            let raw = line[line.index(line.startIndex, offsetBy: 4)..<colon].trimmingCharacters(in: .whitespaces)
            let name = raw.trimmingCharacters(in: CharacterSet(charactersIn: "?\""))
            all.insert(name)
            if !raw.hasSuffix("?") {
                required.insert(name)
            }
        }
        return Members(all: all, required: required)
    }

    /// The members of `name` in the lines of a schema.
    private static func members(of name: String, in lines: [String]) throws -> Members {
        guard let start = lines.firstIndex(where: { $0.hasPrefix("export interface \(name) ") || $0 == "export interface \(name) {" }) else {
            throw Failure.noInterface(name)
        }
        var header = ""
        var index = start
        while !header.contains("{"), index < lines.count {
            header += " " + lines[index]
            index += 1
        }
        var all: Set<String> = []
        var required: Set<String> = []
        if let range = header.range(of: "extends ") {
            let parents = header[range.upperBound...].prefix { $0 != "{" }.split(separator: ",")
            for parent in parents {
                let parentName = parent.trimmingCharacters(in: .whitespaces).prefix { $0.isLetter || $0.isNumber }
                guard !parentName.isEmpty, let inherited = try? members(of: String(parentName), in: lines) else {
                    continue
                }
                all.formUnion(inherited.all)
                required.formUnion(inherited.required)
            }
        }
        while index < lines.count, lines[index] != "}" {
            let line = lines[index]
            index += 1
            guard line.hasPrefix("  "), !line.hasPrefix("   "), let colon = line.firstIndex(of: ":") else {
                continue
            }
            var member = line[line.index(line.startIndex, offsetBy: 2)..<colon].trimmingCharacters(in: .whitespaces)
            let optional = member.hasSuffix("?")
            member = member.trimmingCharacters(in: CharacterSet(charactersIn: "?\""))
            guard !member.isEmpty, !member.hasPrefix("/"), !member.hasPrefix("*"), !member.hasPrefix("[") else {
                continue
            }
            all.insert(member)
            if !optional {
                required.insert(member)
            }
        }
        return Members(all: all, required: required)
    }
}
