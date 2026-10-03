/// A value that the stream reader yields whole: a head section, or a group of the fan-out object whose
/// value is not an object (a content defect the consumer decodes as malformed).
package struct IndexedSection: Sendable {
    /// The key path from the top-level object (`["to_device"]`, or `["rooms", "join"]` for a defect).
    package let path: [JSONKey]
    /// The byte range of the value.
    package let range: Range<Int>
    /// Where the value sits in an in-memory tape.
    let anchor: StreamAnchor
}

/// One member of one group of the fan-out object (for `/sync`, one room of one membership section).
package struct IndexedMember: Sendable {
    /// The group key (`join`, `invite`, `knock`, `leave`).
    package let group: JSONKey
    /// The member key (the room ID).
    package let key: JSONKey
    /// The byte range of the member's value.
    package let range: Range<Int>
    /// The arrays found at the layout's partition paths.
    package let arrays: [IndexedArray]
    /// Where the value sits in an in-memory tape.
    let anchor: StreamAnchor

    /// The arrays that exceed the part budget; they read as `[]` in the member view and are read
    /// through `JSONStreamReader.parts(of:)`.
    package var partitions: [IndexedArray] {
        arrays.filter { $0.placement == .partitioned }
    }
}

/// An array at a partition path of a member.
package struct IndexedArray: Sendable {
    /// The path relative to the member (`["state", "events"]`).
    package let path: [JSONKey]
    /// The byte range of the array, brackets included.
    package let range: Range<Int>
    /// The number of elements.
    package let count: Int
    /// Whether the array is small enough to stay in the member view.
    package let placement: ArrayPlacement
    /// Where the array sits in an in-memory tape.
    let anchor: StreamAnchor
}

/// Whether an indexed array stays inside its member's view.
package enum ArrayPlacement: Sendable, Equatable {
    /// Within the part budget: the member view holds it.
    case inline
    /// Beyond the part budget: the member view holds `[]`, the elements come in parts.
    case partitioned
}

/// Where an indexed value can be read from.
enum StreamAnchor: Sendable {
    /// At this tape index of the reader's in-memory document.
    case tape(Int)
    /// In the reader's source, at the indexed byte range.
    case source
}

/// One item of the head-first order of `JSONStreamReader.items()`.
package enum JSONStreamItem: Sendable {
    /// A head section and its value.
    case section(IndexedSection, JSONView)
    /// A member and its value, partitioned arrays read as `[]`.
    case member(IndexedMember, JSONView)
}

/// One part of a partitioned array.
package struct JSONStreamPart: Sendable {
    /// The part's position, from 0.
    package let index: Int
    /// The elements of the part, in array order.
    package let elements: [JSONView]
}
