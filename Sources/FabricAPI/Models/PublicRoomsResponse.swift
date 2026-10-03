package import FabricJSON

/// A list of the published rooms on the server.
package struct PublicRoomsResponse: JSONCodable, Equatable {
    /// A paginated chunk of published rooms.
    package let chunk: [PublicRoomsChunk]

    /// A pagination token for the response. The absence of this token means there are no more results to
    /// fetch and the client should stop paginating.
    package let nextBatch: String?

    /// A pagination token that allows fetching previous results. The absence of this token means there are no
    /// results before this batch, i.e. this is the first batch.
    package let prevBatch: String?

    /// An estimate on the total number of published rooms, if the server has an estimate.
    package let totalRoomCountEstimate: Int64?

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        chunk: [PublicRoomsChunk],
        nextBatch: String? = nil,
        prevBatch: String? = nil,
        totalRoomCountEstimate: Int64? = nil,
        extensions: JSONObject = JSONObject()
    ) {
        self.chunk = chunk
        self.nextBatch = nextBatch
        self.prevBatch = prevBatch
        self.totalRoomCountEstimate = totalRoomCountEstimate
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        chunk = try json.decode([PublicRoomsChunk].self, at: "chunk")
        nextBatch = try json.decodeOptional(String.self, at: "next_batch")
        prevBatch = try json.decodeOptional(String.self, at: "prev_batch")
        totalRoomCountEstimate = try json.decodeOptional(Int64.self, at: "total_room_count_estimate")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                JSONObject.Member(key: "chunk", value: chunk.jsonValue()),
                nextBatch.map { JSONObject.Member(key: "next_batch", value: $0.jsonValue()) },
                prevBatch.map { JSONObject.Member(key: "prev_batch", value: $0.jsonValue()) },
                totalRoomCountEstimate.map { JSONObject.Member(key: "total_room_count_estimate", value: $0.jsonValue()) },
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["chunk", "next_batch", "prev_batch", "total_room_count_estimate"]
}
