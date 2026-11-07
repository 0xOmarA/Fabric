internal import FabricAgentAccess
internal import FabricJSON
internal import FabricMCP

/// `fixture_numbers {from, count}` (agent access 7, 7.1): a `PagedTool` over a deterministic sequence, so pagination's
/// cursors (sealed with the call's filters and the account's keys, 4.8), page sizes and the end of a list run end to
/// end before a real paged tool needs them. Its position is the next number, which no store change can take away, so a
/// cursor of this tool is never `cursor_expired`.
enum FixtureNumbers: PagedTool {
    /// The account and the sequence.
    struct Input: ToolInput {
        /// The account; optional with one granted account.
        let account: AccountRef?
        /// The first number.
        let from: Int64
        /// How many numbers the sequence holds.
        let count: Int64

        /// The shape.
        static let shape = ObjectShape(
            Input.init(account:from:count:), .account(\.account),
            Field("from", \.from, doc: "The first number of the sequence.", rule: .range(0...1_000_000)),
            Field("count", \.count, doc: "How many numbers the sequence holds.", rule: .range(0...1_000)))
    }

    /// The item.
    typealias Item = FixtureNumber
    /// The position.
    typealias Position = FixtureNumberPosition

    /// The wire name.
    static let name: ToolName = "fixture_numbers"
    /// The title.
    static let title: StaticString = "Fixture Numbers"
    /// What the model reads.
    static let description: ToolDescription = "Test fixture: lists the numbers of a sequence a page at a time."
    /// Read Only.
    static let scope = ScopeRule<Input>.read
    /// Reads nothing but its arguments.
    static let effect = ToolEffect.readsLocalState
    /// Four a page unless the call asks, at most ten.
    static let pageSize = PageSize(standard: 4, maximum: 10)

    /// The numbers from the position (the sequence's start on the first page), at most `limit` of them.
    static func page(_ input: Input, after position: FixtureNumberPosition?, limit: ToolPageLimit, _ context: QueryContext) async throws(ToolError)
        -> PageResult<FixtureNumber, NoSummary, FixtureNumberPosition>
    {
        let end = saturated(input.from, plus: input.count)
        let start = min(max(position?.next ?? input.from, input.from), end)
        let last = min(saturated(start, plus: Int64(limit.count)), end)
        let entries = (start..<last).map { value in
            PageEntry(item: FixtureNumber(value: value), position: FixtureNumberPosition(next: saturated(value, plus: 1)))
        }
        return PageResult(entries: entries, summary: nil, continuation: last < end ? .more : .end)
    }

    /// `value + addend` for a non-negative addend, held at `Int64.max` instead of wrapping, so `start..<last` is never a
    /// reversed range.
    private static func saturated(_ value: Int64, plus addend: Int64) -> Int64 {
        let sum = value.addingReportingOverflow(addend)
        return sum.overflow ? Int64.max : sum.partialValue
    }
}

/// One number of `fixture_numbers`' page.
struct FixtureNumber: PageItem, ToolOutput, Hashable {
    /// The number.
    let value: Int64

    /// The page member.
    static let pageMember: FieldName = "numbers"
    /// The shape.
    static let shape = ObjectShape(FixtureNumber.init(value:), Field("value", \.value, doc: "The number."))
}

/// The position after a number of `fixture_numbers`: the next number to list.
struct FixtureNumberPosition: TokenState, Hashable {
    /// The next number.
    let next: Int64

    /// A position.
    init(next: Int64) {
        self.next = next
    }

    /// Decodes `{"next"}`.
    init(json: JSONView) throws(JSONDecodingError) {
        next = try json.decode(Int64.self, at: "next")
    }

    /// Encodes `{"next"}`.
    func jsonValue() -> JSONValue {
        ["next": .number(JSONNumber(next))]
    }
}
