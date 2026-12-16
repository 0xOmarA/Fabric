internal import FabricCore
internal import FabricJSON
internal import FabricProtocol
package import FabricStore

/// Turns a stored server search page into hits (DC 14.9; SEARCH-08; CR-W6-14): every result the server returned that
/// this store holds and lists, read by event ID on one reader snapshot.
///
/// The account runtime stores each page's results as islands before the page is answered, so every result is in the
/// store by then. The local query cannot list all of them: the server matches by its own token rules (a stemmed
/// "planning" for "plans" fails the local substring post-filter) and searches `m.room.name` and `m.room.topic`, which
/// the index never covers. So a result's text is read here, through the indexer's own classification for a message
/// (`SearchClassifier`: the effective content, edits and decryption included) and from the state content for a name
/// (`content.name`) or a topic (the `text/plain` rendering of `m.topic`, else `content.topic`). The local hits' rules
/// apply: a redacted event, an event without text, a server notice its room ignores (`NoticeVisibility`) and a message
/// whose sender the account ignores are not listed (DC 9.9: tuwunel's search returns an ignored sender's messages,
/// Synapse's does not; a name or topic change is state, which ignoring never hides). Each hit carries the page's
/// `highlights`, and the results card counts exactly the hits listed.
///
/// ```swift
/// let reader = ServerSearchHitReader(readers: readers, plaintext: DecryptedPayloadSearchSource())
/// let hits = try await reader.hits(of: page)
/// ```
package struct ServerSearchHitReader: Sendable {
    /// The readers the hits are read on.
    private let readers: ReaderPool
    /// The indexer's classification, for a message's effective text.
    private let classifier: SearchClassifier

    /// A reader over `readers` reading decrypted payloads from `plaintext`.
    package init(readers: ReaderPool, plaintext: any SearchPlaintextSource) {
        self.readers = readers
        classifier = SearchClassifier(plaintext: plaintext)
    }

    /// The listed hits of `page`, in the page's order.
    package func hits(of page: ServerSearchPage) async throws(SearchFailure) -> [SearchHit] {
        let read = ServerHitRead(classifier: classifier, page: page)
        do throws(StoreFailure) {
            return try await readers.read { snapshot throws(StoreFailure) in try read.hits(in: snapshot) }.value
        } catch {
            switch error {
            case .sealingKeyUnavailable(let reason): throw .keyUnavailable(reason)
            default: throw .store(error)
            }
        }
    }
}

/// The read of one page's hits on a snapshot.
struct ServerHitRead: Sendable {
    /// The indexer's classification.
    let classifier: SearchClassifier
    /// The page.
    let page: ServerSearchPage

    /// The listed hits.
    func hits(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> [SearchHit] {
        var notices = NoticeVisibility()
        var hits: [SearchHit] = []
        for result in page.results {
            if let hit = try hit(of: result, notices: &notices, in: snapshot) {
                hits.append(hit)
            }
        }
        return hits
    }

    /// The hit of one result, or nil when the store does not hold it or it is not listed.
    private func hit(of result: ServerSearchResult, notices: inout NoticeVisibility, in snapshot: borrowing ReadTransaction)
        throws(StoreFailure) -> SearchHit?
    {
        guard case .interned(let reference) = try snapshot.lookup(result.event),
            let stored = try snapshot.query(StoredSearchEventQuery.byNid, reference.nid).first, stored.redaction == .none,
            case .interned(let room) = try snapshot.identifier(of: stored.room)
        else {
            return nil
        }
        let listed: ListedText
        if stored.isState {
            guard let change = Self.stateChange(type: stored.type, raw: stored.raw) else {
                return nil
            }
            listed = change
        } else {
            guard try snapshot.query(SearchRepositorySQL.ignoredSender, reference.nid).isEmpty,
                case .indexable(let counted, let text, let kind) = try classifier.classify(reference.nid, in: snapshot),
                try !notices.hides(kind, in: counted.room, store: snapshot)
            else {
                return nil
            }
            listed = ListedText(text: text, kind: .message)
        }
        let key =
            try snapshot.query(SearchTableSQL.documentByEvent, reference.nid).first?.key
            ?? SearchDocKey.last(of: ClampedTimestamp(stored.originTimestamp, receivedBy: page.receiveLimit))
        return SearchHit(
            event: result.event, room: room, key: key, text: UserText(listed.text), kind: listed.kind,
            emphasis: .serverHighlights(page.highlights))
    }

    /// The text of a name or topic change, or nil for another state event or one without text.
    private static func stateChange(type: String, raw: [UInt8]) -> ListedText? {
        guard let content = try? JSONDocument.parse(raw).root["content"], content.kind == .object else {
            return nil
        }
        let listed: ListedText
        switch type {
        case "m.room.name":
            guard let name = try? RoomNameContent(json: content) else {
                return nil
            }
            listed = ListedText(text: name.name, kind: .roomNameChange)
        case "m.room.topic":
            guard let topic = try? RoomTopicContent(json: content) else {
                return nil
            }
            listed = ListedText(text: topic.plainText, kind: .roomTopicChange)
        default:
            return nil
        }
        return listed.text.allSatisfy(\.isWhitespace) ? nil : listed
    }
}

/// The text a server hit lists and what kind of event it is.
private struct ListedText {
    /// The text.
    let text: String
    /// The kind.
    let kind: SearchHitKind
}
