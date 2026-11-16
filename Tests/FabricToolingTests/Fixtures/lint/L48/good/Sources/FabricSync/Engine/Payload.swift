func read(_ json: JSONView) throws {
    let epoch = try json.decode(Int64.self, at: "roomEpoch")
    let count = try json.decode(Int.self, at: "count")
    let ago = (try? json.decode(Int64.self, at: "last_active_ago")).map(WireNumber.milliseconds)
}
