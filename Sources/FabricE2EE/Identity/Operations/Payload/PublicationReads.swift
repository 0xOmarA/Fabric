package import FabricJSON

/// The reads of EI 1.28 steps 3, 5, 8 and 10 (`/keys/query` of the own user after the identity upload) that did not
/// show the master key the operation generated (B-6, C67).
///
/// The upload was answered 200, so the server holds the new keys; a read that shows the earlier master or none comes
/// from a worker or cache that has not caught up, and it is read again after a growing pause, at most `limit` reads in
/// all. Another valid master, neither ours nor the earlier one, is a later upload by someone else only when two reads in
/// a row show it. Nothing generated is ever dropped on such a read: the private keys stay, in the journal while the
/// operation reads and in the private-key store when it ends without confirmation.
///
/// JSON form `{"looks": n, "another": "b64" | null}`.
struct PublicationReads: Sendable, Equatable, JSONCodable {
    /// Reads in all, the first included, before the operation ends `publicationUnconfirmed`.
    static let limit: Int64 = 8
    /// The longest pause between two reads.
    static let longestPause = Duration.seconds(30)

    /// Reads so far that did not show the generated master.
    var looks: Int64 = 0
    /// The other valid master the last read showed, unpadded Base64; nil when it showed the earlier master or none.
    var another: String?

    /// No such read yet.
    init() {}

    /// Reads from their parts.
    init(looks: Int64, another: String?) {
        self.looks = looks
        self.another = another
    }

    /// Decodes the JSON form.
    init(json: JSONView) throws(JSONDecodingError) {
        looks = try json.decode(Int64.self, at: "looks")
        another = try OperationJSON.optional(String.self, json, "another")
    }

    /// Encodes the JSON form.
    func jsonValue() -> JSONValue {
        ["looks": .number(JSONNumber(looks)), "another": another.map { .string($0) } ?? .null]
    }

    /// The pause before the read that follows `looks` reads: 1, 2, 4, 8 and 16 seconds, then 30.
    static func pause(after looks: Int64) -> Duration {
        guard looks > 0 else {
            return .zero
        }
        let seconds = Int64(1) << min(looks - 1, 5)
        return min(.seconds(seconds), longestPause)
    }
}

/// What one read of the own keys after the identity upload shows (`OperationChecks.weigh`).
enum PublishedMasterRead: Sendable, Equatable {
    /// The generated master.
    case ours
    /// The same other valid master on two reads in a row.
    case another
    /// Not ours, and the reads ran out.
    case exhausted
    /// Not ours yet: read again, with these reads so far.
    case readAgain(PublicationReads)
}
