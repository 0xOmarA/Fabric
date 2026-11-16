func read(_ content: JSONView, _ unsigned: JSONView) {
    let ago = try? content.decode(Int64.self, at: "last_active_ago")
    let sent = try? content.decode(Int64.self, at: "origin_server_ts")
    let age = try? unsigned.member("age").int64()
}
