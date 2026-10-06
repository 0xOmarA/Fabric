import FabricJSON

/// The media sections of an SDP as the call tests read them: kind and direction attribute, in order.
struct SDPSection: Sendable, Equatable {
    /// `audio` or `video`.
    let kind: String
    /// `sendrecv`, `sendonly`, `recvonly` or `inactive` (`sendrecv` when the section names none).
    let direction: String

    /// The sections of `sdp`.
    static func sections(of sdp: String) -> [SDPSection] {
        let lines = sdp.split(whereSeparator: \.isNewline).map(String.init)
        var sections: [SDPSection] = []
        for line in lines {
            if line.hasPrefix("m=") {
                let kind = line.dropFirst(2).split(separator: " ").first.map(String.init) ?? ""
                sections.append(SDPSection(kind: kind, direction: "sendrecv"))
            } else if let last = sections.last, ["a=sendrecv", "a=sendonly", "a=recvonly", "a=inactive"].contains(line) {
                sections[sections.count - 1] = SDPSection(kind: last.kind, direction: String(line.dropFirst(2)))
            }
        }
        return sections
    }

    /// The sections of the description under `key` (`offer`, `answer`) of an event content.
    static func sections(ofContent content: JSONValue, description key: String) throws -> [SDPSection] {
        let document = try JSONDocument.parse(content.encoded())
        return sections(of: try document.root.member(JSONKey(key)).decode(String.self, at: "sdp"))
    }
}
