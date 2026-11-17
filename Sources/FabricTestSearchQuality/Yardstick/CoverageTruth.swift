extension Corpus {
    /// What a coverage note must say for `scope` (one conversation, or nil for every conversation): an entry for each
    /// conversation with a message this Mac does not hold, with the time of its oldest held message when older history
    /// is not downloaded (C6), and its counts of messages waiting for keys and never readable (C4).
    package func coverage(in scope: ConversationID?) -> [YardstickCoverage] {
        var byConversation: [ConversationID: (oldestHeld: Int64?, notDownloaded: Bool, waiting: Int, never: Int)] = [:]
        for message in messages where scope == nil || message.conversation == scope {
            var entry = byConversation[message.conversation] ?? (nil, false, 0, 0)
            switch message.availability {
            case .onThisMac: entry.oldestHeld = min(entry.oldestHeld ?? message.time, message.time)
            case .notDownloaded: entry.notDownloaded = true
            case .waitingForKeys: entry.waiting += 1
            case .neverReadable: entry.never += 1
            }
            byConversation[message.conversation] = entry
        }
        let complete = byConversation
        return complete.keys.sorted().compactMap { id -> YardstickCoverage? in
            guard let entry = complete[id], entry.notDownloaded || entry.waiting > 0 || entry.never > 0 else { return nil }
            return YardstickCoverage(
                conversation: id, searchedBackTo: entry.notDownloaded ? entry.oldestHeld : nil, waitingForKeys: entry.waiting,
                neverReadable: entry.never)
        }
    }
}
