extension Hints {
    init(json: JSONView) throws(JSONDecodingError) {
        joined = WireNumber.count(try json.decode(Int64.self, at: "m.joined_member_count"))
        invited = HintField.readCount("m.invited_member_count", of: json)
        sent = WireNumber.pinnedInstant(try json.decode(Int64.self, at: "origin_server_ts"))
        name = try json.decode(String.self, at: "name")
        // try json.decode(Int64.self, at: "in_a_comment")
    }

    func level(_ view: JSONView) throws -> Int64 {
        let value = try view.int64()
        return value
    }
}
