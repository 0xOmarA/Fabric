extension Chunk {
    init(json: JSONView) throws(JSONDecodingError) {
        // WireNumber.count would bound it; a comment does not.
        members = try json.decode(Int64.self, at: "num_joined_members")
    }
}
