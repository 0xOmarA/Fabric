internal import FabricCrypto
package import FabricAPI
package import FabricCore

/// The previews the person hid, kept as a list of keys in a store of this Mac (the app's user defaults): each key is
/// the SHA-256 of the message's event ID and the link, so the store never holds a URL or any other text of a message.
/// Event IDs are unique across rooms and accounts, so one list serves every account. The newest `capacity` keys are
/// kept; a hide beyond that forgets the oldest.
///
/// ```swift
/// let hidden = HiddenLinkPreviews(store: defaultsStore)
/// hidden.hide(url, of: event)
/// hidden.isHidden(url, of: event)   // true, also after a relaunch
/// ```
package final class HiddenLinkPreviews: LinkPreviewHiding {
    /// The most keys kept.
    package static let capacity = 2_000

    /// Where the keys live.
    private let store: any HiddenLinkPreviewStore
    /// The keys, oldest first.
    private var keys: [String]
    /// The same keys, for lookup.
    private var lookup: Set<String>

    /// The hidden previews kept in `store`.
    package init(store: any HiddenLinkPreviewStore) {
        self.store = store
        keys = store.hiddenLinkPreviewKeys
        lookup = Set(keys)
    }

    /// Whether the preview of `url` under `event` was hidden.
    package func isHidden(_ url: PreviewURL, of event: EventId) -> Bool {
        lookup.contains(Self.key(url, of: event))
    }

    /// Hides the preview of `url` under `event` and keeps the list.
    package func hide(_ url: PreviewURL, of event: EventId) {
        let key = Self.key(url, of: event)
        guard lookup.insert(key).inserted else {
            return
        }
        keys.append(key)
        if keys.count > Self.capacity {
            let dropped = keys.prefix(keys.count - Self.capacity)
            lookup.subtract(dropped)
            keys.removeFirst(dropped.count)
        }
        store.hiddenLinkPreviewKeys = keys
    }

    /// The key of one hidden preview: the hexadecimal SHA-256 of the event ID, a zero byte and the URL.
    static func key(_ url: PreviewURL, of event: EventId) -> String {
        let digest = SHA256Digest.hash(Array(event.rawValue.utf8) + [0] + Array(url.text.utf8))
        return digest.map { byte in
            let text = String(byte, radix: 16)
            return text.count == 1 ? "0" + text : text
        }.joined()
    }
}

/// Where the hidden previews' keys are kept: the app's user defaults in the app, memory in tests.
package protocol HiddenLinkPreviewStore: AnyObject {
    /// The keys, oldest first.
    var hiddenLinkPreviewKeys: [String] { get set }
}

/// Hidden previews' keys in memory, for tests and windows without preferences.
package final class MemoryHiddenLinkPreviewStore: HiddenLinkPreviewStore {
    /// The keys.
    package var hiddenLinkPreviewKeys: [String] = []

    /// An empty store.
    package init() {}
}
