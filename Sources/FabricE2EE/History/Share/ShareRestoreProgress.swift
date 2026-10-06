internal import FabricJSON

/// How far a history share's restore of its room got (EI 1.27, 1.30): the counts its committed merges left, and
/// whether its sessions are still to be fetched or are being merged from a held fetch.
///
/// JSON form, as members of the share's payload: `imported`, `rejected`, and `position` `fetching`, or `merging`
/// with `fetch` (`{"version": v, "id": uuid, "merged": n}`).
///
/// ```swift
/// let restore = ShareRestore(counts: counts, position: .merging(ShareRestoreCursor(version: v, fetch: id, merged: 0)))
/// ```
package struct ShareRestore: Sendable, Equatable {
    /// The sessions imported and refused by the merges that committed.
    package let counts: RestoreRoomCounts
    /// Where the restore stands.
    package let position: ShareRestorePosition

    /// A restore from its parts.
    package init(counts: RestoreRoomCounts, position: ShareRestorePosition) {
        self.counts = counts
        self.position = position
    }

    /// Decodes the members of `json`.
    init(json: JSONView) throws(JSONDecodingError) {
        counts = RestoreRoomCounts(imported: try json.decode(Int64.self, at: "imported"), rejected: try json.decode(Int64.self, at: "rejected"))
        switch try json.decode(String.self, at: "position") {
        case "fetching":
            position = .fetching
        case "merging":
            let fetch = try json.member("fetch")
            let merged = try fetch.decode(Int.self, at: "merged")
            guard let version = try? BackupVersion(try fetch.decode(String.self, at: "version")),
                let id = ShareFetchID(text: try fetch.decode(String.self, at: "id")), merged >= 0
            else {
                throw PayloadIDs.violation("e2ee.shareHistory.fetch")
            }
            position = .merging(ShareRestoreCursor(version: version, fetch: id, merged: merged))
        default:
            throw PayloadIDs.violation("e2ee.shareHistory.position")
        }
    }

    /// Writes the members into `object`.
    func write(into object: inout JSONObject) {
        object["imported"] = .number(JSONNumber(counts.imported))
        object["rejected"] = .number(JSONNumber(counts.rejected))
        switch position {
        case .fetching:
            object["position"] = "fetching"
        case .merging(let cursor):
            object["position"] = "merging"
            object["fetch"] = [
                "version": .string(cursor.version.rawValue), "id": .string(cursor.fetch.text), "merged": .number(JSONNumber(cursor.merged)),
            ]
        }
    }
}

/// Where a history share's restore stands.
package enum ShareRestorePosition: Sendable, Equatable {
    /// The room's sessions are to be fetched (again: the held fetch was lost to a restart or a handover).
    case fetching
    /// The held fetch is being merged.
    case merging(ShareRestoreCursor)
}

/// A held fetch of a history share's restore and how far committed transactions merged it.
package struct ShareRestoreCursor: Sendable, Equatable {
    /// The backup version the sessions came from.
    package let version: BackupVersion
    /// The ID the decrypted sessions are held under.
    package let fetch: ShareFetchID
    /// How many of them, in merge order, committed transactions merged.
    package let merged: Int

    /// The same fetch with `merged` sessions merged.
    func advanced(to merged: Int) -> ShareRestoreCursor {
        ShareRestoreCursor(version: version, fetch: fetch, merged: merged)
    }
}
