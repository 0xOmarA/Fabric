import Foundation

/// The `Content-Range` of a `206` answer to a single-range request: `bytes <first>-<last>/<complete length>`
/// (RFC 9110 section 14.4).
///
/// A resumed download writes a `206` body after the bytes it already holds only when this header says the
/// body starts exactly there; the collector and the coordinator both parse it with this one type, so they
/// can never disagree about what a header means.
///
/// ```swift
/// let range = ContentRange(header: "bytes 600-999/1000")   // first 600, last 999, complete length 1000
/// ```
struct ContentRange: Sendable, Equatable {
    /// The offset of the body's first byte in the representation.
    let first: Int64
    /// The offset of the body's last byte.
    let last: Int64
    /// The representation's full size, when the server stated it.
    let completeLength: CompleteLength

    /// Parses a header value; `nil` for anything but one satisfied byte range (an unsatisfied `bytes */n`,
    /// another unit, a malformed or inverted range).
    init?(header: String) {
        let text = header.trimmingCharacters(in: .whitespaces)
        guard text.hasPrefix("bytes ") else {
            return nil
        }
        let parts = text.dropFirst("bytes ".count).split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2 else {
            return nil
        }
        let bounds = parts[0].split(separator: "-", omittingEmptySubsequences: false)
        guard bounds.count == 2, let first = Int64(bounds[0]), let last = Int64(bounds[1]), first >= 0, last >= first
        else {
            return nil
        }
        switch parts[1] {
        case "*":
            completeLength = .unstated
        default:
            guard let length = Int64(parts[1]), length > last else {
                return nil
            }
            completeLength = .stated(length)
        }
        self.first = first
        self.last = last
    }

    /// Whether the body runs from `offset` to the end of the representation: what an open-ended
    /// `Range: bytes=<offset>-` request must receive to complete the file.
    func continuesToEnd(from offset: Int64) -> Bool {
        guard first == offset else {
            return false
        }
        switch completeLength {
        case .stated(let length): return last == length - 1
        case .unstated: return true
        }
    }
}

/// The complete length part of `Content-Range`.
enum CompleteLength: Sendable, Equatable {
    /// The representation has this many bytes.
    case stated(Int64)
    /// The server wrote `*`.
    case unstated
}
