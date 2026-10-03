/// What pass 1 found.
struct StreamIndexResult {
    /// Head sections in byte order.
    let sections: [IndexedSection]
    /// Fan-out members in byte order.
    let members: [IndexedMember]
}

/// Pass 1 over an in-memory body: walks the tape of the parsed document.
enum TapeStreamIndexer {
    /// Indexes `document` by `layout`.
    static func index(_ document: JSONDocument, layout: JSONStreamLayout) throws(JSONStreamError) -> StreamIndexResult {
        let root = document.root
        guard root.kind == .object else {
            throw .notAnObject
        }
        var sections: [IndexedSection] = []
        var members: [IndexedMember] = []
        for section in memberList(of: root) {
            guard section.key == layout.fanOutKey, section.value.kind == .object else {
                sections.append(IndexedSection(path: [section.key], range: section.value.byteRange, anchor: .tape(section.value.index)))
                continue
            }
            for group in memberList(of: section.value) {
                guard group.value.kind == .object else {
                    sections.append(
                        IndexedSection(path: [section.key, group.key], range: group.value.byteRange, anchor: .tape(group.value.index)))
                    continue
                }
                members += memberList(of: group.value).map { member in
                    IndexedMember(
                        group: group.key, key: member.key, range: member.value.byteRange,
                        arrays: arrays(in: member.value, layout: layout), anchor: .tape(member.value.index))
                }
            }
        }
        return StreamIndexResult(sections: sections, members: members)
    }

    /// The members of an object view (the caller checked the kind).
    private static func memberList(of view: JSONView) -> [JSONMember] {
        (try? view.members()) ?? []
    }

    /// The arrays at the layout's partition paths inside one member.
    private static func arrays(in member: JSONView, layout: JSONStreamLayout) -> [IndexedArray] {
        layout.partitionPaths.compactMap { path in
            let target = path.reduce(Optional(member)) { view, key in view?[key] }
            guard let target, target.kind == .array else {
                return nil
            }
            return IndexedArray(
                path: path, range: target.byteRange, count: target.count,
                placement: StreamPlacement.of(count: target.count, bytes: target.byteCount, budget: layout.partBudget),
                anchor: .tape(target.index))
        }
    }
}

/// Pass 1 over a source body: one streaming tokenizer pass in fixed-size chunks.
enum SourceStreamIndexer {
    /// Indexes `source` by `layout`.
    static func index(_ source: any JSONByteSource, layout: JSONStreamLayout) throws(JSONStreamError) -> StreamIndexResult {
        var walker = IndexWalker(layout: layout)
        var tokenizer = JSONTokenizer(cursor: ByteCursor(source: SourceChunkReader(source: source, range: 0..<source.byteCount)))
        while true {
            let token: JSONToken
            do {
                token = try tokenizer.next(capture: walker.wantsKeys ? .keep : .skip)
            } catch {
                throw .grammar(error)
            }
            switch token {
            case .end:
                return StreamIndexResult(sections: walker.sections, members: walker.members)
            case .objectStart, .objectEnd, .arrayStart, .arrayEnd, .key, .string, .number, .literal:
                try walker.consume(token)
            }
        }
    }
}

/// Decides whether an array stays in its member's view.
enum StreamPlacement {
    /// `.partitioned` when the array exceeds either bound of the budget.
    static func of(count: Int, bytes: Int, budget: PartBudget) -> ArrayPlacement {
        count > budget.maxElements || bytes > budget.maxBytes ? .partitioned : .inline
    }
}

/// Tracks the key path while tokens stream past and records indexed ranges.
private struct IndexWalker {
    /// The layout.
    private let layout: JSONStreamLayout
    /// Open containers, innermost last.
    private var frames: [IndexFrame] = []
    /// Sections found so far.
    private(set) var sections: [IndexedSection] = []
    /// Members found so far.
    private(set) var members: [IndexedMember] = []
    /// Arrays found inside the member being walked.
    private var memberArrays: [IndexedArray] = []

    /// Starts a walk.
    init(layout: JSONStreamLayout) {
        self.layout = layout
    }

    /// Whether the next key must be captured to decide roles.
    var wantsKeys: Bool {
        switch frames.last?.role {
        case .root, .fanOut, .group, .member, .inside: true
        case .section, .trackedArray, .untracked, .none: false
        }
    }

    /// Consumes one token.
    mutating func consume(_ token: JSONToken) throws(JSONStreamError) {
        switch token {
        case .key(let key):
            guard !frames.isEmpty else {
                return
            }
            frames[frames.count - 1].key = wantsKeys ? JSONKey(Self.decode(key)) : nil
        case .objectStart(let offset):
            try open(.object, at: offset)
        case .arrayStart(let offset):
            try open(.array, at: offset)
        case .objectEnd(let end), .arrayEnd(let end):
            close(at: end)
        case .string(let token):
            try scalar(token.range)
        case .number(let range), .literal(_, let range):
            try scalar(range)
        case .end:
            break
        }
    }

    /// A container value starts.
    private mutating func open(_ shape: ValueShape, at offset: Int) throws(JSONStreamError) {
        let role = try childRole(shape)
        countInTrackedArray()
        if case .member = role {
            memberArrays = []
        }
        frames.append(IndexFrame(role: role, start: offset))
    }

    /// The innermost container ends.
    private mutating func close(at end: Int) {
        let frame = frames.removeLast()
        record(frame.role, range: frame.start..<end, count: frame.elementCount)
    }

    /// A scalar value.
    private mutating func scalar(_ range: JSONByteRange) throws(JSONStreamError) {
        let role = try childRole(.scalar)
        countInTrackedArray()
        record(role, range: range.start..<range.end, count: 0)
    }

    /// Records a finished value according to its role.
    private mutating func record(_ role: FrameRole, range: Range<Int>, count: Int) {
        switch role {
        case .section(let path):
            sections.append(IndexedSection(path: path, range: range, anchor: .source))
        case .member(let group, let key):
            members.append(IndexedMember(group: group, key: key, range: range, arrays: memberArrays, anchor: .source))
            memberArrays = []
        case .trackedArray(let path):
            memberArrays.append(
                IndexedArray(
                    path: path, range: range, count: count,
                    placement: StreamPlacement.of(count: count, bytes: range.count, budget: layout.partBudget), anchor: .source))
        case .root, .fanOut, .group, .inside, .untracked:
            break
        }
    }

    /// Counts an element of the innermost tracked array.
    private mutating func countInTrackedArray() {
        guard let last = frames.last, case .trackedArray = last.role else {
            return
        }
        frames[frames.count - 1].elementCount += 1
    }

    /// The role of a value that starts inside the innermost frame.
    private func childRole(_ shape: ValueShape) throws(JSONStreamError) -> FrameRole {
        guard let parent = frames.last else {
            guard shape == .object else {
                throw .notAnObject
            }
            return .root
        }
        switch parent.role {
        case .section, .trackedArray, .untracked:
            return .untracked
        case .root, .fanOut, .group, .member, .inside:
            break
        }
        guard let key = parent.key else {
            return .untracked
        }
        switch parent.role {
        case .root:
            return key == layout.fanOutKey && shape == .object ? .fanOut : .section([key])
        case .fanOut:
            return shape == .object ? .group(key) : .section([layout.fanOutKey, key])
        case .group(let group):
            return .member(group: group, key: key)
        case .member:
            return insideRole([key], shape: shape)
        case .inside(let path):
            return insideRole(path + [key], shape: shape)
        case .section, .trackedArray, .untracked:
            return .untracked
        }
    }

    /// The role of a value at `path` inside a member.
    private func insideRole(_ path: [JSONKey], shape: ValueShape) -> FrameRole {
        if layout.partitionPaths.contains(path) {
            return shape == .array ? .trackedArray(path) : .untracked
        }
        let leadsToPartition = layout.partitionPaths.contains { $0.count > path.count && Array($0.prefix(path.count)) == path }
        return leadsToPartition && shape == .object ? .inside(path) : .untracked
    }

    /// The decoded text of a captured key.
    private static func decode(_ token: JSONStringToken) -> String {
        let quoted = [UInt8(ascii: "\"")] + token.captured + [UInt8(ascii: "\"")]
        return JSONStringDecoding.string(quoted, start: 0, end: quoted.count, form: token.form)
    }
}

/// One open container during the index pass.
private struct IndexFrame {
    /// What the container is for the index.
    let role: FrameRole
    /// The offset of its opening bracket.
    let start: Int
    /// The current key, when the role needs keys.
    var key: JSONKey?
    /// Elements seen, for tracked arrays.
    var elementCount = 0

    /// A frame without a key yet.
    init(role: FrameRole, start: Int) {
        self.role = role
        self.start = start
    }
}

/// What a value is for the index.
private enum FrameRole {
    /// The top-level object.
    case root
    /// The fan-out object.
    case fanOut
    /// One group of the fan-out object.
    case group(JSONKey)
    /// A value yielded whole.
    case section([JSONKey])
    /// One member of a group.
    case member(group: JSONKey, key: JSONKey)
    /// An object inside a member on the way to a partition path.
    case inside([JSONKey])
    /// An array at a partition path.
    case trackedArray([JSONKey])
    /// Anything else.
    case untracked
}

/// The shape of a starting value.
private enum ValueShape {
    /// An object.
    case object
    /// An array.
    case array
    /// A string, number or literal.
    case scalar
}

/// Byte ranges of views for the stream indexer.
extension JSONView {
    /// The byte range of the value in its document.
    var byteRange: Range<Int> {
        let entry = document.tape[index]
        return Int(entry.start)..<Int(entry.end)
    }
}
