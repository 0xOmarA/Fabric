internal import CryptoKit
internal import Foundation

/// How many entries one page of a list method holds (agent access 7.1): `tools/list`, `resources/list` and
/// `resources/templates/list` answer this many and a `nextCursor` while more follow, so no listing outgrows a frame
/// however many tools a later release registers.
package enum ListPageSize: Sendable, Hashable {
    /// 50 entries: every production composition.
    case standard
    /// 8 entries: the test host serving the fixture catalog (`--agent-access fixtures`), so its few dozen tools span
    /// several pages and the generic tests read a listing over every page (AA-G1).
    case fixtureCatalog

    /// The entries of one page.
    package var entries: Int {
        switch self {
        case .standard: 50
        case .fixtureCatalog: 8
        }
    }
}

/// The list a cursor belongs to, part of what its digest binds, so a `tools/list` cursor never pages resources.
package enum PagedList: String, Sendable, Hashable, CaseIterable {
    /// `tools/list`.
    case tools
    /// `resources/list`.
    case resources
    /// `resources/templates/list`.
    case resourceTemplates
}

/// One page of a listing and the cursor of the next, `nil` on the last page.
package struct ListPageSlice<Entry: Sendable>: Sendable {
    /// The page's entries, in listing order.
    package let entries: [Entry]
    /// The `nextCursor` to send, `nil` when the page ends the listing.
    package let next: String?
}

/// A listing cut into pages (agent access 7.1, 4.8, CR-W12-112). The cursor is `l1.` and base64url of the next entry's
/// offset and a 16-byte SHA-256 digest that binds the list, the viewer (the measured client), that offset and the
/// identities of the whole listing in order. A listing spans every granted account and exists before any grant, so no
/// account key can seal it; it carries nothing but an offset into the viewer's own listing, which the viewer already
/// reads, so a digest is all it needs: a tampered cursor, another client's, another list's, or one into a listing that
/// changed since (a grant changed and `list_changed` went out) no longer matches and is `-32602`, and the same listing
/// gives the same cursors after an agent restart.
package enum ListPaging {
    /// The prefix of a list cursor, distinct from a tool's page cursor (`c1.`), so neither opens as the other.
    package static let prefix = "l1."

    /// The page of `entries` that `cursor` starts (`nil`: the first page), `size` entries at most. `identities` names
    /// each entry (a tool's name, a resource's URI) in the same order; `viewer` names the client the listing is for. A
    /// cursor that does not match this listing and viewer is `-32602`.
    package static func page<Entry: Sendable>(
        _ entries: [Entry], identities: [String], list: PagedList, viewer: String, size: ListPageSize, cursor: String?
    ) throws(MCPFault) -> ListPageSlice<Entry> {
        let start: Int
        if let cursor {
            start = try offset(of: cursor, identities: identities, list: list, viewer: viewer)
        } else {
            start = 0
        }
        let end = min(start + size.entries, entries.count)
        let next = end < entries.count ? text(offset: end, identities: identities, list: list, viewer: viewer) : nil
        return ListPageSlice(entries: Array(entries[start..<end]), next: next)
    }

    /// The offset `cursor` names, when its digest matches this listing and viewer at that offset and the offset lies
    /// inside the listing; a cursor never names the first entry, which needs none.
    private static func offset(of cursor: String, identities: [String], list: PagedList, viewer: String) throws(MCPFault) -> Int {
        let invalid = MCPFault(code: .invalidParams, message: "Invalid cursor.")
        guard cursor.hasPrefix(prefix), let bytes = try? Base64URL.decode(String(cursor.dropFirst(prefix.count))),
            bytes.count == 4 + digestLength
        else {
            throw invalid
        }
        let offset = bytes.prefix(4).reduce(0) { value, byte in value << 8 | Int(byte) }
        guard offset > 0, offset < identities.count,
            Array(bytes.dropFirst(4)) == digest(offset: offset, identities: identities, list: list, viewer: viewer)
        else {
            throw invalid
        }
        return offset
    }

    /// The cursor of the page that starts at `offset`.
    private static func text(offset: Int, identities: [String], list: PagedList, viewer: String) -> String {
        let position = (0..<4).reversed().map { shift in UInt8(truncatingIfNeeded: offset >> (shift * 8)) }
        return prefix + Base64URL.encode(Data(position + digest(offset: offset, identities: identities, list: list, viewer: viewer)))
    }

    /// The digest's length in bytes.
    private static let digestLength = 16

    /// The first 16 bytes of SHA-256 over the list, the viewer, the offset and every identity, each part ended by a
    /// newline, which no part holds (tool names and URIs have none, and an identity with one is escaped), so no two
    /// listings share the input.
    private static func digest(offset: Int, identities: [String], list: PagedList, viewer: String) -> [UInt8] {
        var input = "fabric.agentAccess.list\n\(list.rawValue)\n\(viewer)\n\(offset)\n"
        for identity in identities {
            input += identity.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\n", with: "\\n") + "\n"
        }
        return Array(SHA256.hash(data: Data(input.utf8)).prefix(digestLength))
    }
}
