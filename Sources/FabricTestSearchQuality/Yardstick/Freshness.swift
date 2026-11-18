/// An engine that takes the corpus's changes after it is built (spec P5 and C9: a message is findable the moment it
/// is shown; an edit by its new words and no longer by its old; a deleted message gone; a message decrypted later
/// findable then). Optional: an engine that does not adopt it is not judged on freshness.
package protocol IncrementalSearchEngine: SearchEngineUnderTest {
    /// Takes one change, as the timeline shows it.
    func apply(_ change: CorpusChange) async throws
}

/// One change to the chat after an engine was built.
package enum CorpusChange: Sendable, Hashable {
    /// A new message, shown.
    case added(Message)
    /// A message edited to `text`.
    case edited(MessageID, text: String)
    /// A message deleted.
    case deleted(MessageID)
    /// A message that waited for keys, now readable.
    case decrypted(MessageID)
}

/// The freshness scenario: each change, then the query that must see it at once.
package enum Freshness {
    /// What `engine` got wrong, step by step; empty when every change was visible on the next page.
    package static func violations(of engine: some IncrementalSearchEngine, on corpus: Corpus) async throws -> [String] {
        let id = MessageID("fresh-0")
        let added = Message(
            id: id, conversation: ConversationID(0), sender: PersonID(13), time: corpus.now - 60_000, text: "jabiru draft is up for review")
        var faults: [String] = []
        try await engine.apply(.added(added))
        if try await !lists(engine, "jabiru", id) { faults.append("an added message is not found by its words") }
        try await engine.apply(.edited(id, text: "kagu draft is up for review"))
        if try await lists(engine, "jabiru", id) { faults.append("an edited message is still found by its old words") }
        if try await !lists(engine, "kagu", id) { faults.append("an edited message is not found by its new words") }
        try await engine.apply(.deleted(id))
        if try await lists(engine, "kagu", id) { faults.append("a deleted message is still found") }
        if let waiting = corpus.messages.first(where: { $0.availability == .waitingForKeys && !$0.text.isEmpty }),
            let word = ReferenceText.foldedWords(of: waiting.text).first(where: { $0.count >= 5 })
        {
            if try await lists(engine, word, waiting.id) { faults.append("a message waiting for keys is found before its key") }
            try await engine.apply(.decrypted(waiting.id))
            if try await !lists(engine, word, waiting.id) { faults.append("a message decrypted later is not found") }
        }
        return faults
    }

    /// Whether every page of `query` lists `id`.
    private static func lists(_ engine: some IncrementalSearchEngine, _ query: String, _ id: MessageID) async throws -> Bool {
        var request = YardstickRequest(query: query)
        for _ in 0..<YardstickRun.pageLimit {
            let page = try await engine.page(request)
            if page.hits.contains(where: { $0.message == id }) { return true }
            guard let next = page.next else { return false }
            request = YardstickRequest(query: query, after: next)
        }
        return false
    }
}
