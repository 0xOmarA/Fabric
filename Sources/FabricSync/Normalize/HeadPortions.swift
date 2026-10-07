internal import FabricCore
internal import FabricJSON
internal import FabricProtocol

/// The head units of one response, produced one at a time (backbone 2.1 `SegmentBudget`, 2.2 steps 2 to 4).
///
/// To-device events come in server order, in portions of one part of their array each (at most `toDeviceEvents`
/// events or `partBytes` of them, `SegmentBudget.toDevicePart`); the last portion carries the key metadata and the
/// account data, and a head without to-device events is one such portion. A portion's events are decoded only when
/// it is produced, from the part that holds them, so the cursor never holds more than the part it is applying
/// (attack R2-PERFORMANCE-10 keeps the head first; BB-A22 keeps it small). A section that was decoded whole (no
/// single `events` array) is cut into portions of `toDeviceEvents`.
///
/// ```swift
/// var portions = head.portions(budget: .standard)
/// while let unit = try portions.next() { ... }   // .toDeviceOnly ... .complete
/// ```
struct HeadPortions {
    /// Sources not started yet, in server order.
    private var sources: IndexingIterator<[ToDeviceSource]>
    /// The parts of the streamed source being read.
    private var parts: JSONStreamParts?
    /// Elements of the current part (or decoded events of the current source) not yet emitted; `.none` as soon as
    /// they are used up, so a drained part's document is released before the next part is read.
    private var pending = PendingEvents.none
    /// Every to-device event of the response.
    private let total: Int
    /// Events emitted so far.
    private var emitted = 0
    /// The key metadata of the last portion.
    private let keyMetadata: KeyMetadata
    /// The account data of the last portion.
    private let accountData: [Decoded<AccountDataEvent>]
    /// The most events of one portion.
    private let portionSize: Int
    /// Whether the last portion was produced.
    private var finished = false

    /// The portions of `toDevice`, with `keyMetadata` and `accountData` in the last.
    init(toDevice: ToDeviceEvents, keyMetadata: KeyMetadata, accountData: [Decoded<AccountDataEvent>], budget: SegmentBudget) {
        sources = toDevice.sources.makeIterator()
        total = toDevice.count
        self.keyMetadata = keyMetadata
        self.accountData = accountData
        portionSize = budget.toDeviceEvents
    }

    /// Whether another portion follows.
    var hasMore: Bool {
        !finished
    }

    /// The next portion, or `nil` after the last.
    mutating func next() throws(NormalizeError) -> HeadUnit? {
        guard !finished else {
            return nil
        }
        let events = try nextEvents()
        emitted += events.count
        let last = emitted >= total || events.isEmpty
        let unknown = KeyMetadata(
            deviceLists: .unknown(.notReportedByServer), oneTimeKeyCounts: .unknown(.notReportedByServer),
            unusedFallbackKeyTypes: .unknown(.notReportedByServer))
        finished = last
        return HeadUnit(
            segment: HeadSegment(toDevice: events, keyMetadata: last ? keyMetadata : unknown, accountData: last ? accountData : []),
            portion: last ? .complete : .toDeviceOnly, responseToDeviceCount: total)
    }

    /// Up to `portionSize` events of the current part or source, moving on to the next part or source when it is
    /// used up; empty only when every source is exhausted.
    private mutating func nextEvents() throws(NormalizeError) -> [Decoded<ToDeviceEvent>] {
        while true {
            switch pending {
            case .views(let views) where !views.isEmpty:
                let taken = views.prefix(portionSize)
                let rest = views.dropFirst(taken.count)
                pending = rest.isEmpty ? .none : .views(rest)
                return taken.map { Decoded<ToDeviceEvent>.decode(from: $0) }
            case .decoded(let events) where !events.isEmpty:
                let taken = events.prefix(portionSize)
                let rest = events.dropFirst(taken.count)
                pending = rest.isEmpty ? .none : .decoded(rest)
                return Array(taken)
            case .none, .views, .decoded:
                guard try advance() else {
                    return []
                }
            }
        }
    }

    /// Loads the next part of the streamed source, or the next source; returns whether anything was loaded.
    private mutating func advance() throws(NormalizeError) -> Bool {
        if var current = parts {
            let part: JSONStreamPart?
            do {
                part = try current.next()
            } catch {
                throw .unreadable(error)
            }
            if let part {
                parts = current
                pending = .views(part.elements[...])
                return true
            }
            parts = nil
        }
        guard let source = sources.next() else {
            pending = .none
            return false
        }
        switch source {
        case .streamed(let streamed):
            do {
                parts = try streamed.reader.parts(of: streamed.array)
            } catch {
                throw .unreadable(error)
            }
            pending = .none
        case .decoded(let events):
            pending = .decoded(events[...])
        }
        return true
    }
}

/// What the current part or source has left to emit.
private enum PendingEvents {
    /// Nothing loaded.
    case none
    /// Elements of a part of a streamed array, decoded when emitted.
    case views(ArraySlice<JSONView>)
    /// Events of a section that was decoded whole.
    case decoded(ArraySlice<Decoded<ToDeviceEvent>>)
}
