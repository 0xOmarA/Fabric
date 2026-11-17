import FabricAPI
import FabricJSON
import Foundation

/// The partial file of one download destination and the record that says how to continue it (ES 1.3.8,
/// Law 13: an interrupted transfer resumes instead of restarting from zero).
///
/// Both live beside the destination under fixed names, `.<name>.download` and `.<name>.download-resume`, so a
/// later `download` call into the same destination finds what an interrupted one left, whichever caller
/// retries. The record holds the request's path and query and the validator of the representation the bytes
/// came from; a partial file without a record, or with a record of another request, is never continued. The
/// files are written only by the coordinator, and one destination has at most one download running at a time
/// (the media repository keeps one fetch per resource).
///
/// ```swift
/// let partial = PartialDownload(destination: target.destination, resource: request.download.resourceText)
/// let start = partial.resumePoint()   // .continuing(offset: 600_000, validator: .entityTag("\"a1\""))
/// ```
struct PartialDownload: Sendable {
    /// The bytes received so far.
    let file: URL
    /// The continuation record.
    let record: URL
    /// The request's path and query: the resource the bytes belong to.
    let resource: String

    /// The partial download of `resource` into `destination`.
    init(destination: URL, resource: String) {
        let directory = destination.deletingLastPathComponent()
        let name = destination.lastPathComponent
        file = directory.appending(path: ".\(name).download", directoryHint: .notDirectory)
        record = directory.appending(path: ".\(name).download-resume", directoryHint: .notDirectory)
        self.resource = resource
    }

    /// Where the next request starts: after the partial file's bytes when its record names this resource and
    /// a validator and the file holds at least one byte, else the whole body.
    func resumePoint() -> ResumePoint {
        guard let saved = savedRecord(), saved.resource == resource, let offset = Self.size(of: file), offset > 0 else {
            return .wholeBody
        }
        return .continuing(offset: offset, validator: saved.validator)
    }

    /// Keeps or discards what an exchange that failed with `failure` left, given the head it recorded (if
    /// any) and where it started. Bytes are kept only when a later request can continue them provably: the
    /// head offered ranges with a strong validator, or a continuation's 206 extended the same representation.
    func settle(after head: ResponseHead?, start: ResumePoint, failure: NetworkFailure) {
        switch failure {
        case .rejected, .protocolViolation(.tooLarge):
            // A refused request, or an answer longer than any file the server holds (`ResponseBounds`): nothing of it
            // is worth continuing.
            discard()
            return
        default:
            break
        }
        guard let head, (200..<300).contains(head.status) else {
            /* No 2xx head means nothing new was written: a continuation keeps what it had, a whole-body request
               had nothing worth continuing. */
            if case .wholeBody = start {
                discard()
            }
            return
        }
        guard head.status == 206 else {
            keepIfContinuable(head)
            return
        }
        guard case .continuing(let offset, _) = start,
            head.headers.value(of: "Content-Range").flatMap(ContentRange.init(header:))?.first == offset
        else {
            discard()
            return
        }
    }

    /// Deletes the partial file and its record.
    func discard() {
        try? FileManager.default.removeItem(at: file)
        try? FileManager.default.removeItem(at: record)
    }

    /// Deletes the record once the file was installed (the partial file itself was moved into place).
    func forgetRecord() {
        try? FileManager.default.removeItem(at: record)
    }

    /// Records the validator of a whole-body answer that offered ranges, so its bytes can be continued, or
    /// discards the bytes when the answer offered nothing to continue them with.
    private func keepIfContinuable(_ head: ResponseHead) {
        let acceptsRanges = head.headers.value(of: "Accept-Ranges").map { value in
            value.split(separator: ",").contains { $0.trimmingCharacters(in: .whitespaces).lowercased() == "bytes" }
        }
        guard acceptsRanges == true, let validator = DownloadValidator(headers: head.headers),
            let size = Self.size(of: file), size > 0
        else {
            discard()
            return
        }
        let document: JSONValue = ["resource": .string(resource), "validator": validator.json]
        do {
            try Data(document.encoded()).write(to: record, options: .atomic)
        } catch {
            discard()
        }
    }

    /// The record on disk, or `nil` when it is missing or unreadable.
    private func savedRecord() -> SavedRecord? {
        guard let data = try? Data(contentsOf: record), let document = try? JSONDocument.parse(data),
            let resource = try? document.root.decode(String.self, at: "resource"),
            let validator = try? DownloadValidator(json: document.root.member("validator"))
        else {
            return nil
        }
        return SavedRecord(resource: resource, validator: validator)
    }

    /// The size of a file, or `nil` when it does not exist.
    static func size(of url: URL) -> Int64? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path(percentEncoded: false)),
            let size = attributes[.size] as? NSNumber
        else {
            return nil
        }
        return size.int64Value
    }
}

/// Where a download request starts.
enum ResumePoint: Sendable, Equatable {
    /// The whole body.
    case wholeBody
    /// The bytes after `offset`, provided the representation still has `validator`.
    case continuing(offset: Int64, validator: DownloadValidator)

    /// The body the transport writes.
    var bodyStart: BodyStart {
        switch self {
        case .wholeBody: .wholeBody
        case .continuing(let offset, _): .continuing(fromOffset: offset)
        }
    }

    /// The bytes already in place, from which progress counts.
    var alreadyCompleted: Int64 {
        switch self {
        case .wholeBody: 0
        case .continuing(let offset, _): offset
        }
    }

    /// The request headers: identity encoding always (byte ranges count bytes of the representation as
    /// sent, which a transparently decoded body would not match), plus `Range` and `If-Range` when continuing,
    /// so a changed representation is answered with its whole body instead of a mismatched tail.
    var headers: [RequestHeader] {
        let identity = RequestHeader(name: "Accept-Encoding", value: "identity")
        switch self {
        case .wholeBody:
            return [identity]
        case .continuing(let offset, let validator):
            return [
                identity, RequestHeader(name: "Range", value: "bytes=\(offset)-"),
                RequestHeader(name: "If-Range", value: validator.headerValue),
            ]
        }
    }
}

/// The validator a continued request is made conditional on (RFC 9110 section 13.1.5): a strong entity tag,
/// else the last-modified date. A weak entity tag cannot make a range request conditional.
enum DownloadValidator: Sendable, Equatable {
    /// A strong `ETag`, quotes included.
    case entityTag(String)
    /// A `Last-Modified` date as the server wrote it.
    case lastModified(String)

    /// The validator a head offers, or `nil` when it has neither a strong entity tag nor a date.
    init?(headers: ResponseHeaders) {
        if let tag = headers.value(of: "ETag"), tag.hasPrefix("\"") {
            self = .entityTag(tag)
        } else if let date = headers.value(of: "Last-Modified"), !date.isEmpty {
            self = .lastModified(date)
        } else {
            return nil
        }
    }

    /// Reads the record's form.
    init(json: JSONView) throws(JSONDecodingError) {
        if let tag = try json.decodeIfPresent(String.self, at: "etag") {
            self = .entityTag(tag)
        } else {
            self = .lastModified(try json.decode(String.self, at: "last_modified"))
        }
    }

    /// The `If-Range` value.
    var headerValue: String {
        switch self {
        case .entityTag(let tag): tag
        case .lastModified(let date): date
        }
    }

    /// The record's form.
    var json: JSONValue {
        switch self {
        case .entityTag(let tag): ["etag": .string(tag)]
        case .lastModified(let date): ["last_modified": .string(date)]
        }
    }
}

/// A continuation record as read from disk.
private struct SavedRecord {
    /// The request's path and query.
    let resource: String
    /// The validator of the bytes in the partial file.
    let validator: DownloadValidator
}
