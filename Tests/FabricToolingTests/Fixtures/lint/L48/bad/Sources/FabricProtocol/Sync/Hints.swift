extension Hints {
    init(json: JSONView) throws(JSONDecodingError) {
        joined = try json.decode(Int64.self, at: "m.joined_member_count")
        invited = HintField.read("m.invited_member_count", of: json) { view throws(JSONDecodingError) in try view.int64() }
        level = try json.decodeIfPresent(Int.self, at: "level")
    }
}
