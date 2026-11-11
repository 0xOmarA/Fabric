import FabricJSON
import FabricTestHarness
import Testing

/// AA-G18 `tokensAreBoundToTheirClient` (agent access 4.8, 17.5): the body `scripts/generate-tool-case-index.sh` runs in
/// `Generic/Generated/TokensGeneric/`, one suite per scenario file whose test takes that file's cases in both eras, on
/// the fixture host. The case's call (its smallest page, for a tool that takes a `limit`) gives tokens: page cursors,
/// event cursors and media handles by their prefixes, operation handles by their grammar, a confirmation token in a
/// `confirmation_required` error. Each goes back the way the answer says it does (the output member's "Pass as <input>"
/// for a cursor, `get_operation` for an operation handle, `confirmation` for a confirmation token) from another approved
/// client of the same account and scope, and changed in one character from its own client: both are refused with
/// `cursor_invalid` or `operation_not_found` and no data; a confirmation token that opens to nothing confirms nothing,
/// so its call is asked again with `confirmation_required` and no data (4.7). A tool whose case returns no token has nothing to check. A
/// new scenario file adds its cases here with no edit.
///
/// The token's own client does not send it back: following a cursor reads beyond what the case's world prepared
/// (`read_messages`' older page reaches the gap before alice's join, whose fill waits on the agent's manual clock, which
/// nothing moves during a call). That a token works for its own client is what the paging tests show (AA-I4,
/// `ReadMessagesToolTests`), and `TokensGenericFaultTests` shows this oracle sending a cursor back the way the answer
/// says and finding it used.
///
/// The function takes `toolCase` and `era` first and becomes one generated test of each suite; `test` and `file`
/// default to the generated test's, which names its tenant and its rig report. Each call builds its own `ProcessRig`,
/// scratch scope (the generated suite's `.scratchDirectory`) and `ServerFarm` tenant, so the generated suites run side
/// by side without `.serialized`; each case holds one of the generic cases' slots while it runs (the generated suite's
/// `.genericCaseSlot`, its reason at `GenericCaseSlots`). `TokensGenericFaultTests` shows the same oracle finding the
/// host's seeded leaked cursor.
enum TokensGeneric {
    /// No token the case's call gives works for another client, or changed.
    static func tokensAreBoundToTheirClient(
        toolCase: ToolCase, era: MCPClientEra, test: String = #function, file: String = #fileID
    ) async throws {
        try GenericCaseSlots.required()

        // Arrange
        // Act
        let findings = try await tokenFindings(of: toolCase, era: era, catalog: .withFixtures, test: test, file: file)

        // Assert
        #expect(findings == [])
    }

    /// What AA-G18's oracle finds wrong with `toolCase` in `era` on a host serving `catalog`: none when every token its
    /// call gave is refused to another client and changed.
    static func tokenFindings(
        of toolCase: ToolCase, era: MCPClientEra, catalog: ServedCatalog, test: String, file: String
    ) async throws -> [TokenFinding] {
        try GenericCaseSlots.required()
        return try await MCPScenario.with(catalog: catalog, test: test, file: file) { kit in
            let owner = try await kit.client(.readAndSend, era: era)
            let other = try await kit.client(.readAndSend, era: era)
            let listing = try await owner.listing()
            let tool = try ListedTool.named(toolCase.tool, in: listing)
            let output = try ListedSchemas.named(toolCase.tool, in: listing).output
            var arguments = try await kit.bind(toolCase, for: tool).arguments
            if toolCase.arguments["limit"] == nil, let limit = tool.properties["limit"], let smallest = try? limit.decode(Int64.self, at: "minimum") {
                arguments["limit"] = .number(JSONNumber(smallest))
            }

            let answer = try await owner.callTool(tool.name, arguments: arguments)
            var findings: [TokenFinding] = []
            for token in IssuedToken.all(in: answer, outputSchema: output) {
                guard let use = token.use(by: tool, arguments: arguments) else {
                    findings.append(.noWayBack(token.path))
                    continue
                }
                let theirs = TokenAnswer(try await other.callTool(use.tool, arguments: use.arguments(token.text)))
                let changed = TokenAnswer(try await owner.callTool(use.tool, arguments: use.arguments(token.changed)))
                if !theirs.refuses(token) {
                    findings.append(.otherClientUsed(token.path, theirs.description))
                }
                if !changed.refuses(token) {
                    findings.append(.changedTokenUsed(token.path, changed.description))
                }
            }
            for client in [owner, other] {
                try await client.disconnect()
                await client.stop()
            }
            return findings
        }
    }
}

/// What AA-G18 found wrong with one case (agent access 4.8, 17.5).
enum TokenFinding: Sendable, Equatable {
    /// A token at this path of the answer that no rule says how to use.
    case noWayBack(String)
    /// Another client's use of the token at this path was not refused as unknown: its answer.
    case otherClientUsed(String, String)
    /// The token at this path, changed in one character, was not refused as unknown: its answer.
    case changedTokenUsed(String, String)
}

/// How a call that sent a token back was answered.
struct TokenAnswer: Sendable, CustomStringConvertible {
    /// The refusals that read like a token that never existed (4.8).
    static let unknown: Set<String> = ["cursor_invalid", "operation_not_found"]

    /// The error code, `nil` for an answer that is no error.
    let code: String?

    /// The answer of the SDK's `call_tool` result.
    init(_ result: JSONView) {
        code =
            (try? result.decode(Bool.self, at: "is_error")) == true
            ? ((try? result.member("meta").member("app.fabric/error").decode(String.self, at: "code")) ?? "unknown") : nil
    }

    /// Whether it was refused as an unknown token, with no data.
    var refusedAsUnknown: Bool {
        code.map(Self.unknown.contains) ?? false
    }

    /// Whether `token`'s use was refused with no data: as an unknown token, or, for a confirmation token, by asking
    /// again, since a confirmation that opens to nothing confirms nothing and the call plans and asks for itself (4.7).
    func refuses(_ token: IssuedToken) -> Bool {
        refusedAsUnknown || (token.isConfirmation && code == "confirmation_required")
    }

    /// The answer as a failure shows it.
    var description: String {
        code ?? "data"
    }
}

/// One token a call gave (agent access 4.8): where it was, its text and how it goes back.
struct IssuedToken: Sendable, Equatable {
    /// The sealed tokens' prefixes (`TokenPrefix`): page cursor, event cursor, state or confirmation, media handle.
    static let prefixes = ["c1.", "e1.", "s1.", "m1."]

    /// The JSON Pointer of the token in the answer (`/structured/next_cursor`, `/meta/app.fabric~1error/confirmation`).
    let path: String
    /// The text.
    let text: String
    /// The input the answer's schema says it goes back as ("Pass as <input>"), `nil` when it says none.
    let passedAs: String?

    /// The path of a confirmation token in a `confirmation_required` error.
    static let confirmationPath = "/meta/app.fabric~1error/confirmation"

    /// Whether it is the confirmation token of a `confirmation_required` error.
    var isConfirmation: Bool {
        path == Self.confirmationPath
    }

    /// Every token of a `call_tool` answer: the strings of its structured result that are sealed tokens or operation
    /// handles, each with the input its output member names, and a confirmation token of a `confirmation_required`
    /// error. Each text once.
    static func all(in answer: JSONView, outputSchema: JSONValue?) -> [IssuedToken] {
        var found: [IssuedToken] = []
        if let structured = try? answer.member("structured").value() {
            collect(structured, at: "/structured", passedAs: nil, schema: outputSchema, into: &found)
        }
        if let confirmation = try? answer.member("meta").member("app.fabric/error").decode(String.self, at: "confirmation") {
            found.append(IssuedToken(path: confirmationPath, text: confirmation, passedAs: "confirmation"))
        }
        var seen: Set<String> = []
        return found.filter { seen.insert($0.text).inserted }
    }

    /// The tokens of `value` at `path`, its schema `schema` naming the input a member goes back as.
    private static func collect(_ value: JSONValue, at path: String, passedAs: String?, schema: JSONValue?, into found: inout [IssuedToken]) {
        switch value {
        case .string(let text) where isToken(text):
            found.append(IssuedToken(path: path, text: text, passedAs: passedAs))
        case .object(let object):
            let properties: JSONObject? = if case .object(let members)? = schema, case .object(let properties)? = members["properties"] { properties } else { nil }
            for member in object.members {
                let memberSchema = properties?[member.key]
                collect(
                    member.value, at: path + "/" + member.key.rawValue, passedAs: Self.passedAs(memberSchema), schema: memberSchema, into: &found)
            }
        case .array(let elements):
            let items: JSONValue? = if case .object(let members)? = schema { members["items"] } else { nil }
            for (index, element) in elements.enumerated() {
                collect(element, at: path + "/\(index)", passedAs: nil, schema: items, into: &found)
            }
        default:
            break
        }
    }

    /// The input a member's schema says its token goes back as: the word after "Pass as " in its description.
    private static func passedAs(_ schema: JSONValue?) -> String? {
        guard case .object(let members)? = schema, case .string(let description)? = members["description"] else {
            return nil
        }
        let words = description.split(separator: " ", maxSplits: 3)
        guard words.count >= 3, words[0] == "Pass", words[1] == "as" else {
            return nil
        }
        let name = words[2].prefix { $0.isLetter || $0.isNumber || $0 == "_" }
        return name.isEmpty ? nil : String(name)
    }

    /// Whether `text` is a sealed token or an operation handle.
    static func isToken(_ text: String) -> Bool {
        if isOperationHandle(text) {
            return true
        }
        guard let prefix = prefixes.first(where: text.hasPrefix) else {
            return false
        }
        let body = text.dropFirst(prefix.count)
        return body.count >= 20 && body.allSatisfy(isBase64URL)
    }

    /// `op_` and 22 characters of base64url.
    static func isOperationHandle(_ text: String) -> Bool {
        text.hasPrefix("op_") && text.count == 25 && text.dropFirst(3).allSatisfy(isBase64URL)
    }

    /// A character of base64url.
    private static func isBase64URL(_ character: Character) -> Bool {
        character.isASCII && (character.isLetter || character.isNumber || character == "-" || character == "_")
    }

    /// The token changed in one character at its middle, still of its grammar.
    var changed: String {
        var characters = Array(text)
        let head = Self.isOperationHandle(text) ? 3 : (Self.prefixes.first(where: text.hasPrefix)?.count ?? 0)
        let index = head + (characters.count - head) / 2
        characters[index] = characters[index] == "A" ? "B" : "A"
        return String(characters)
    }

    /// How the token goes back to the server: the same tool with the token as the input its member names (the call's
    /// other arguments kept, since a cursor carries the call's filters), `get_operation` for an operation handle; `nil`
    /// when no rule applies.
    func use(by tool: ListedTool, arguments: JSONObject) -> TokenUse? {
        if let passedAs, tool.properties[passedAs] != nil {
            return TokenUse(tool: tool.name, base: arguments, input: passedAs)
        }
        if Self.isOperationHandle(text) {
            return TokenUse(tool: "get_operation", base: [:], input: "operation")
        }
        return nil
    }
}

/// A call that sends a token back.
struct TokenUse: Sendable {
    /// The tool called.
    let tool: String
    /// Its other arguments.
    let base: JSONObject
    /// The input that takes the token.
    let input: String

    /// The arguments with `token` as the input.
    func arguments(_ token: String) -> JSONObject {
        var arguments = base
        arguments[JSONKey(input)] = .string(token)
        return arguments
    }
}
