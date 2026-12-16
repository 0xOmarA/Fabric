package import FabricCore
package import FabricTextLayout
internal import Foundation

/// Measured heights of timeline rows, per room, for the most recently shown rooms (ES 1.8.5: "heights for 10"
/// rooms; backbone CR-W3-8).
///
/// `heightOfRow` is a lookup here; a miss is measured off the main actor and stored. The cache holds the rooms most
/// recently used and drops the least recently used room as a whole when an eleventh arrives, and each room holds at
/// most `entriesPerRoom` measurements, so its size never follows the account (C77).
///
/// ```swift
/// if let measured = heights.measurement(for: key, in: timeline) { return measured.height }
/// heights.store(await TextLayoutEngine.measure([request]).first, for: key, in: timeline)
/// ```
package final class HeightCache {
    /// Rooms whose heights stay cached.
    package static let rooms = 10
    /// Measurements one room keeps (a full window plus prefetch).
    package static let entriesPerRoom = 1_000

    /// The measurements per room, least recently used first.
    private var store = RecencyStore<TimelineKey, [LayoutKey: TextMeasurement]>(capacity: HeightCache.rooms)

    /// An empty cache.
    package init() {}

    /// The cached measurement of `key` in `timeline`; marks the room recently used.
    package func measurement(for key: LayoutKey, in timeline: TimelineKey) -> TextMeasurement? {
        store.touch(timeline)?[key]
    }

    /// Stores a measurement. A room at its entry limit first lets go of its measurements at other widths than this
    /// one's (a window resized, or a card opened beside, leaves a set at each width it passed through), and starts
    /// afresh only when this width's alone fill it: the rows shown keep their heights through a resize.
    package func store(_ measurement: TextMeasurement, for key: LayoutKey, in timeline: TimelineKey) {
        store.update(timeline, default: [:]) { entries in
            if entries.count >= Self.entriesPerRoom {
                entries = entries.filter { $0.key.width == key.width }
                if entries.count >= Self.entriesPerRoom {
                    entries.removeAll(keepingCapacity: true)
                }
            }
            entries[key] = measurement
        }
    }

    /// The rooms held.
    package var roomCount: Int {
        store.count
    }

    /// The measurements held across rooms.
    package var entryCount: Int {
        store.values.reduce(0) { $0 + $1.count }
    }
}

/// Prepared Core Text lines of timeline rows, for the most recently shown rooms and within a byte budget (ES 1.8.5:
/// "items and layouts for 5" rooms; backbone CR-W3-8, 6.5: non-`Sendable` text is cached only on the main actor).
///
/// Each entry's cost is estimated from its string and lines; when the total passes `byteBudget`, whole rooms are
/// dropped least recently used first, never the room being stored into.
package final class PreparedTextCache {
    /// Rooms whose prepared lines stay cached.
    package static let rooms = 5
    /// The budget for every room together.
    package static let byteBudget = 24 * 1_024 * 1_024

    /// The prepared texts per room.
    private var store = RecencyStore<TimelineKey, [LayoutKey: CachedPreparedText]>(capacity: PreparedTextCache.rooms)
    /// The estimated bytes held.
    package private(set) var bytes = 0

    /// An empty cache.
    package init() {}

    /// The prepared text of `key` in `timeline`; marks the room recently used.
    package func text(for key: LayoutKey, in timeline: TimelineKey) -> PreparedText? {
        store.touch(timeline)?[key]?.text
    }

    /// Stores a prepared text and drops the least recently used rooms while over budget.
    package func store(_ text: PreparedText, for key: LayoutKey, in timeline: TimelineKey) {
        let cost = Self.cost(of: text)
        let evictions = store.update(timeline, default: [:]) { entries in
            let previous = entries.updateValue(CachedPreparedText(text: text, cost: cost), forKey: key)
            bytes += cost - (previous?.cost ?? 0)
        }
        for evicted in evictions {
            bytes -= evicted.values.reduce(0) { $0 + $1.cost }
        }
        while bytes > Self.byteBudget, let evicted = store.removeOldest(keeping: timeline) {
            bytes -= evicted.values.reduce(0) { $0 + $1.cost }
        }
    }

    /// The rooms held.
    package var roomCount: Int {
        store.count
    }

    /// The estimated cost of a prepared text: its UTF-16 storage, typesetter objects and ink geometry.
    private static func cost(of text: PreparedText) -> Int {
        let inkBytes = text.lineInks.reduce(0) { $0 + $1.count * MemoryLayout<LineInkSegment>.stride }
        return text.attributedString.length * 16 + text.lines.count * 512 + 256 + inkBytes
    }
}

/// One cached prepared text with its estimated cost.
private struct CachedPreparedText {
    /// The text.
    let text: PreparedText
    /// Its estimated bytes.
    let cost: Int
}

/// A small least-recently-used map of whole values (rooms), with a fixed capacity.
struct RecencyStore<Key: Hashable, Value> {
    /// The most keys held.
    let capacity: Int
    /// The values.
    private var entries: [Key: Value] = [:]
    /// The keys, least recently used first.
    private var order: [Key] = []

    /// An empty store of `capacity` keys.
    init(capacity: Int) {
        self.capacity = capacity
    }

    /// The number of keys held.
    var count: Int {
        entries.count
    }

    /// The values held.
    var values: Dictionary<Key, Value>.Values {
        entries.values
    }

    /// The value of `key`, marking it most recently used.
    mutating func touch(_ key: Key) -> Value? {
        guard let value = entries[key] else {
            return nil
        }
        moveToEnd(key)
        return value
    }

    /// Stores `value` for `key` as most recently used; returns the values dropped to stay within capacity.
    @discardableResult
    mutating func set(_ value: Value, for key: Key) -> [Value] {
        entries[key] = value
        return inserted(key)
    }

    /// Changes the stored value in place. Reading a room dictionary out and writing it back would copy
    /// every layout key on each insertion because the store still owns the original dictionary.
    @discardableResult
    mutating func update(_ key: Key, default initial: @autoclosure () -> Value, _ change: (inout Value) -> Void) -> [Value] {
        change(&entries[key, default: initial()])
        return inserted(key)
    }

    /// Marks a write as the latest use and returns any values displaced by it.
    private mutating func inserted(_ key: Key) -> [Value] {
        moveToEnd(key)
        var dropped: [Value] = []
        while order.count > capacity, let oldest = order.first {
            order.removeFirst()
            if let value = entries.removeValue(forKey: oldest) {
                dropped.append(value)
            }
        }
        return dropped
    }

    /// Removes the least recently used key other than `kept`; nil when only `kept` (or nothing) is left.
    mutating func removeOldest(keeping kept: Key) -> Value? {
        guard let index = order.firstIndex(where: { $0 != kept }) else {
            return nil
        }
        let key = order.remove(at: index)
        return entries.removeValue(forKey: key)
    }

    /// Moves `key` to the most recently used end.
    private mutating func moveToEnd(_ key: Key) {
        guard order.last != key else { return }
        if let index = order.firstIndex(of: key) {
            order.remove(at: index)
        }
        order.append(key)
    }
}
