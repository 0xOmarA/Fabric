package import FabricJSON
package import FabricMCP

/// A tool whose output is a page (agent access 5.3, 7.1): the body reads one page from the engine's own continuation;
/// the framework adds `cursor` and `limit` to the input and `next_cursor` to the output, seals the position with the
/// call's filters (4.8), and stops a page early at the result budget with the cursor of the last item kept.
package protocol PagedTool: AccessTool where Output == Page<Item, Summary> {
    /// One item of the page.
    associatedtype Item: PageItem
    /// Page-level fields (`total_estimate`); `NoSummary` when none.
    associatedtype Summary: SchemaObject = NoSummary
    /// The engine's own continuation, sealed into the cursor.
    associatedtype Position: TokenState
    /// The default and the largest `limit`.
    static var pageSize: PageSize { get }
    /// Reads one page from `position` (`nil`: the first page), at most `limit` items; a position whose store data is
    /// gone is `cursor_expired`.
    static func page(_ input: Input, after position: Position?, limit: ToolPageLimit, _ context: QueryContext) async throws(ToolError)
        -> PageResult<Item, Summary, Position>
}

/// An item a page lists, with the member name its list takes in the page (`conversations`), so a page reads as the
/// tool's own output and no tool writes the page shape.
package protocol PageItem: SchemaValue {
    /// The page member that lists the items.
    static var pageMember: FieldName { get }
}

/// A page (agent access 5.10, 7.1): the items, the page-level fields, and `next_cursor` when there is more. An empty
/// page is plain: an empty list and no cursor.
package struct Page<Item: PageItem, Summary: SchemaObject>: ToolOutput {
    /// The items, in the engine's order.
    package let items: [Item]
    /// Page-level fields, when the tool has them.
    package let summary: Summary?
    /// The cursor of the next page, absent on the last.
    package let nextCursor: PageCursorText?

    /// A page; only the framework builds one.
    package init(items: [Item], summary: Summary?, nextCursor: PageCursorText?) {
        self.items = items
        self.summary = summary
        self.nextCursor = nextCursor
    }

    /// The items under the item type's member, the summary and the cursor.
    package static var shape: ObjectShape<Page> {
        ObjectShape(
            Page.init(items:summary:nextCursor:), Field(Item.pageMember, \.items, doc: "The items of this page."),
            Field("summary", \.summary, doc: "Facts about the whole list."),
            Field("next_cursor", \.nextCursor, doc: "Pass as cursor to get the next page; absent on the last page."))
    }
}

/// No page-level fields.
package struct NoSummary: SchemaObject, Hashable {
    /// The empty value.
    package init() {}

    /// No fields.
    package static let shape = ObjectShape(NoSummary.init)
}

/// A sealed page cursor as the client carries it: opaque text. Outputs only; a cursor a client sends comes in as the
/// `cursor` framework argument and is opened, never trusted.
package struct PageCursorText: SchemaValue, Hashable {
    /// The token's text.
    package let text: String

    /// The text of a sealed token.
    package init(_ token: SealedToken) {
        text = token.text
    }

    /// Text read back.
    private init(text: String) {
        self.text = text
    }

    /// `string`.
    package static var schema: JSONSchema {
        JSONSchema(["type": "string", "description": "An opaque cursor Fabric gave this client."])
    }

    /// Decodes a string (the kit reads outputs back).
    package init(schemaJSON: JSONView) throws(SchemaFault) {
        guard schemaJSON.kind == .string, let text = try? schemaJSON.string() else {
            throw .invalid(JSONPointer.root, .type(.string))
        }
        self.init(text: text)
    }

    /// The text.
    package func schemaJSON() -> JSONValue {
        .string(text)
    }
}

/// A paged tool's default and largest `limit` (agent access 7.1).
package struct PageSize: Sendable, Hashable {
    /// The `limit` of a call that names none.
    package let standard: Int64
    /// The largest `limit` a call may name.
    package let maximum: Int64

    /// A size; the catalog refuses one whose standard is not between 1 and the maximum, or whose maximum passes 200.
    package init(standard: Int64, maximum: Int64) {
        self.standard = standard
        self.maximum = maximum
    }

    /// The largest maximum the catalog accepts.
    package static let largestMaximum: Int64 = 200

    /// Whether the size is one the catalog accepts.
    var isValid: Bool {
        (1...Self.largestMaximum).contains(maximum) && (1...maximum).contains(standard)
    }
}

/// How many items a page may hold, from the call's `limit` or the tool's default.
package struct ToolPageLimit: Sendable, Hashable {
    /// The count, between 1 and the tool's maximum.
    package let count: Int

    /// A limit the framework checked.
    init(count: Int) {
        self.count = count
    }
}

/// One page as a body read it (agent access 7.1): each item with the position just after it, so the framework can
/// stop at any item the budget reaches and still hand out an exact cursor.
package struct PageResult<Item: PageItem, Summary: SchemaObject, Position: TokenState>: Sendable {
    /// The items with their positions, in order.
    package let entries: [PageEntry<Item, Position>]
    /// Page-level fields.
    package let summary: Summary?
    /// Whether more items follow the last entry.
    package let continuation: PageContinuation

    /// A page from its parts.
    package init(entries: [PageEntry<Item, Position>], summary: Summary?, continuation: PageContinuation) {
        self.entries = entries
        self.summary = summary
        self.continuation = continuation
    }
}

/// One item of a page with the position after it.
package struct PageEntry<Item: PageItem, Position: TokenState>: Sendable {
    /// The item.
    package let item: Item
    /// The position after it, where the next page starts if this item is the last one sent.
    package let position: Position

    /// An entry from its parts.
    package init(item: Item, position: Position) {
        self.item = item
        self.position = position
    }
}

/// Whether a page is the last.
package enum PageContinuation: Sendable, Hashable {
    /// Items follow the last entry.
    case more
    /// The list ends with the last entry.
    case end
}
