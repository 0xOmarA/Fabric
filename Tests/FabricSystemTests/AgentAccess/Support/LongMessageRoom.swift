import FabricCore
import FabricJSON
import FabricTestHarness

/// The world's long-message room (agent access 17.3, AA-G15): a room bob created and alice joined, holding
/// `messageCount` messages of bob's of `messageCharacters` characters each, so a page of them, even with each message's
/// text cut to 8,000 characters (15.4), passes the result budget of 48,000 characters and must shrink. Its messages
/// after alice's join are fewer than the live filter's timeline limit, so the owner's store holds them all; the store
/// still has a gap before her join, so a page asks for at most `messageCount` items: one more than that,
/// which a page reads to know there is more, is still a message after the join, and no page waits for a fill on a clock
/// a generic case never moves.
enum LongMessageRoom {
    /// How many long messages the room holds.
    static let messageCount = 10
    /// How long each message is, in characters: more than read_messages keeps of one message.
    static let messageCharacters = 9_000

    /// The text of the `number`th long message.
    static func text(_ number: Int) -> String {
        let line = "Long message \(number) for the result budget, written out at length. "
        return String(String(repeating: line, count: messageCharacters / line.count + 1).prefix(messageCharacters))
    }

    /// Creates the room as bob with alice joined and posts the long messages, oldest first.
    static func build(on rig: ProcessRig, bob: TestAccount, alice: TestAccount) async throws -> RoomId {
        let room = try await rig.room(createdBy: bob, joining: [alice])
        for number in 1...messageCount {
            try await rig.post(text(number), to: room, as: bob, transaction: "long-message-\(number)")
        }
        return room
    }
}

/// What AA-G15 `resultsStayUnderTheBudget` found wrong with one answer (agent access 7.1, 17.5): none when every text
/// block stays under the budget, the tool shrank its answer instead of refusing it, and an answer over the long-message
/// room carried each cursor its output declares.
enum ResultSizeFinding: Sendable, Equatable {
    /// A text block of the answer held this many characters, at or over `ResultSizeOracle.budget`.
    case textOverBudget(Int)
    /// The answer was `result_too_large` instead of a smaller page.
    case refusedAsTooLarge
    /// An answer over the long-message room left out these cursors its output declares, so the rest cannot be read.
    case missingCursors([String])
}

extension MCPScenario {
    /// Runs `toolCase` through `client` under AA-G15's oracle (agent access 7.1, 17.5): the case is bound with its plain
    /// room role on the world's long-message room (`WorldPart.longMessageRoom`) and a `limit` the tool takes at its
    /// largest up to the room's long messages, which the room fills without reaching the gap before alice's join; the
    /// answer's text blocks each stay under 48,000 characters, the tool is never `result_too_large`, and
    /// when the call read the long-message room every member of its output whose name ends in `cursor` is present.
    func resultSizeFindings(of toolCase: ToolCase, client: MCPClientPeer) async throws -> [ResultSizeFinding] {
        let listing = try await client.listing()
        let tool = try ListedTool.named(toolCase.tool, in: listing)
        let long = try await worldPart { try await $0.room(.longMessageRoom) }
        bindPlainRole(to: long)
        let bound = try await bind(toolCase, for: tool)
        var arguments = bound.arguments
        if let limit = tool.properties["limit"], let largest = try? limit.decode(Int64.self, at: "maximum") {
            arguments["limit"] = .number(JSONNumber(min(largest, Int64(LongMessageRoom.messageCount))))
        }
        let answer = try await client.callTool(tool.name, arguments: arguments)
        try await settle()
        let cursors = bound.rooms.byRole[.plain] == long ? Self.cursorMembers(of: Self.outputSchemas(in: listing)[tool.name]) : []
        return ResultSizeOracle.findings(of: answer, requiring: cursors)
    }

    /// The top-level members of an output schema whose names end in `cursor`, sorted.
    static func cursorMembers(of schema: JSONView?) -> [String] {
        let members = (try? schema?.member("properties").members()) ?? []
        return members.map(\.key.rawValue).filter { $0.hasSuffix("cursor") }.sorted()
    }
}

/// AA-G15's oracle over one call's answer as the SDK read it (agent access 7.1, 17.5).
enum ResultSizeOracle {
    /// The result budget of 7.1 in characters, as AA-G15 states it (the kit reads the catalog's descriptors and the
    /// wire only, lint L34).
    static let budget = 48_000

    /// What `answer` breaks: a text block at or over the budget, a `result_too_large` refusal, or, when it is no error,
    /// a member of `cursors` its structured content leaves out.
    static func findings(of answer: JSONView, requiring cursors: [String]) -> [ResultSizeFinding] {
        var found: [ResultSizeFinding] = []
        for block in (try? answer.member("content").elements()) ?? [] {
            let characters = ((try? block.decode(String.self, at: "text")) ?? "").count
            if characters >= budget {
                found.append(.textOverBudget(characters))
            }
        }
        if ToolCallAnswer(answer).leadingCode == "result_too_large" {
            found.append(.refusedAsTooLarge)
        }
        if !cursors.isEmpty, (try? answer.decode(Bool.self, at: "is_error")) != true {
            let structured = try? answer.member("structured")
            let missing = cursors.filter { structured?[JSONKey($0)] == nil }
            if !missing.isEmpty {
                found.append(.missingCursors(missing))
            }
        }
        return found
    }
}
