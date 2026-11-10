internal import FabricAgentAccess
internal import FabricJSON
internal import FabricMCP

/// `fixture_numbers {from, count, repeats, cursor, limit}` as `--seeded-fault leaked-token` serves it (agent access
/// 17.5, AA-G18's seeded fault): the fixture's sequence a page at a time under the same arguments, its cursor in
/// `next_cursor` and back in `cursor` as the paged fixture's are, but the cursor is the next number in plain text,
/// sealed under no key and bound to no client, so another client's call with it reads the next page.
enum LeakedTokenNumbers: QueryTool {
    /// The fixture's arguments, with the page's `cursor` and `limit` as its own fields.
    struct Input: ToolInput {
        /// The account; optional with one granted account.
        let account: AccountRef?
        /// The first number.
        let from: Int64
        /// How many numbers the sequence holds.
        let count: Int64
        /// How many times each number's `repeated` list holds it; 0 gives no list.
        let repeats: Int64
        /// The cursor of the page to read, absent for the first.
        let cursor: LeakedCursor?
        /// How many numbers at most.
        let limit: Int64

        /// The shape.
        static let shape = ObjectShape(
            Input.init(account:from:count:repeats:cursor:limit:), .account(\.account),
            Field("from", \.from, doc: "The first number of the sequence.", rule: .range(0...1_000_000)),
            Field("count", \.count, doc: "How many numbers the sequence holds.", rule: .range(0...1_000)),
            Field(
                "repeats", \.repeats, doc: "How many times each number repeats in its repeated list; none by default.", rule: .range(0...20_000),
                default: 0),
            Field("cursor", \.cursor, doc: "The next_cursor of the previous page; leave it out for the first page."),
            Field("limit", \.limit, doc: "How many items at most.", rule: .range(1...10), default: 4))
    }

    /// One page.
    struct Output: ToolOutput {
        /// The numbers of the page.
        let numbers: [FixtureNumber]
        /// The cursor of the next page, absent on the last.
        let nextCursor: LeakedCursor?

        /// The shape.
        static let shape = ObjectShape(
            Output.init(numbers:nextCursor:), Field("numbers", \.numbers, doc: "The items of this page."),
            Field("next_cursor", \.nextCursor, doc: "Pass as cursor to get the next page; absent on the last page."))
    }

    /// The wire name: the fixture's.
    static let name: ToolName = "fixture_numbers"
    /// The title.
    static let title: StaticString = "Fixture Numbers"
    /// What the model reads.
    static let description: ToolDescription = "Test fixture: lists the numbers of a sequence a page at a time."
    /// Read Only.
    static let scope = ScopeRule<Input>.read
    /// Reads nothing but its arguments.
    static let effect = ToolEffect.readsLocalState

    /// The numbers from the cursor's position (the sequence's start without one), at most `limit` of them; a cursor
    /// that names no position is `cursor_invalid`.
    static func run(_ input: Input, _ context: QueryContext) async throws(ToolError) -> Output {
        let end = input.from.addingReportingOverflow(input.count).overflow ? Int64.max : input.from + input.count
        var start = input.from
        if let cursor = input.cursor {
            guard let next = cursor.next else {
                throw .cursorInvalid
            }
            start = next
        }
        start = min(max(start, input.from), end)
        let last = min(start.addingReportingOverflow(input.limit).overflow ? Int64.max : start + input.limit, end)
        let numbers = (start..<last).map { value in
            FixtureNumber(value: value, repeated: input.repeats > 0 ? Array(repeating: value, count: Int(input.repeats)) : nil)
        }
        return Output(numbers: numbers, nextCursor: last < end ? LeakedCursor(next: last) : nil)
    }
}

/// The variant's cursor: `c1.leakedposition` and the next number in twenty digits, shaped like a sealed page cursor
/// (its prefix and an unpadded base64url body) and holding nothing sealed.
struct LeakedCursor: SchemaValue, Hashable {
    /// What every cursor starts with.
    static let head = "c1.leakedposition"

    /// The text as the client carries it.
    let text: String

    /// The cursor of the position `next`.
    init(next: Int64) {
        let digits = String(next)
        text = Self.head + String(repeating: "0", count: max(0, 20 - digits.count)) + digits
    }

    /// The position the text names, `nil` for text that names none.
    var next: Int64? {
        guard text.hasPrefix(Self.head) else {
            return nil
        }
        return Int64(text.dropFirst(Self.head.count))
    }

    /// `string` of at most 4,096 characters, as the paged fixture's `cursor`.
    static var schema: JSONSchema {
        JSONSchema(["type": "string", "maxLength": 4_096])
    }

    /// Any string of at most 4,096 characters; the body reads its position.
    init(schemaJSON: JSONView) throws(SchemaFault) {
        guard schemaJSON.kind == .string, let text = try? schemaJSON.string() else {
            throw .invalid(JSONPointer.root, .type(.string))
        }
        guard text.unicodeScalars.count <= 4_096 else {
            throw .invalid(JSONPointer.root, .length)
        }
        self.text = text
    }

    /// The text.
    func schemaJSON() -> JSONValue {
        .string(text)
    }
}
