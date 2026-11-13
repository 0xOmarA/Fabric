internal import Foundation

/// A type whose `description` is safe to show in clear in the unified log (backbone 7.2): it holds no identifier, no
/// user content, no server-written text and no secret, only case names, counts, durations and Fabric's own random IDs.
///
/// A value reaches a `.public` interpolation of `Log` only through this conformance, a `String` the call site builds,
/// or `\(cases: value)`; the overload every other `CustomStringConvertible` value takes has no `.public` (lint L47
/// keeps a call site from building its `String` with `String(describing:)` or a `description`). Conforming a type is a
/// review: its description, today and as it changes, must stay within the list above.
///
/// ```swift
/// extension RoomDecryptionSummary: PublicLogValue {}   // counts and reason cases only
/// Log.crypto.notice("room decryption: \(summary, privacy: .public)")
/// ```
package protocol PublicLogValue: CustomStringConvertible {}

/// A count or an index.
extension Int: PublicLogValue {}
/// A small number.
extension Int16: PublicLogValue {}
/// A status code or a number.
extension Int32: PublicLogValue {}
/// A count, a nid or a sequence number.
extension Int64: PublicLogValue {}
/// A count.
extension UInt: PublicLogValue {}
/// A small number.
extension UInt16: PublicLogValue {}
/// A number.
extension UInt32: PublicLogValue {}
/// A count or a Fabric-made number.
extension UInt64: PublicLogValue {}
/// A measurement.
extension Double: PublicLogValue {}
/// A measurement.
extension Float: PublicLogValue {}
/// A flag.
extension Bool: PublicLogValue {}
/// A duration.
extension Duration: PublicLogValue {}
/// A literal written in Fabric's own source.
extension StaticString: PublicLogValue {}
/// A list of safe values. Bytes are not safe values (`UInt8` and `Int8` do not conform), so a byte array, which is how
/// keys, key checks and store IDs are held, never prints its bytes: `\(cases:)` shows its count.
extension Array: PublicLogValue where Element: PublicLogValue {}

/// A value's shape as a log line shows it (`\(cases: value)`; backbone 7.2): what an error or an outcome *is*, never
/// what it carries.
///
/// | Part of the value | Shown as |
/// |-------------------|----------|
/// | a `PublicLogValue` (numbers, Booleans, durations, reviewed types) | its description, in clear |
/// | an enum case | its name, then its payload by these rules: `http(status: 404, body: <private>)` |
/// | an identifier (`ByteIdentified`: user, room, event, device IDs, server names, account keys, …) | hash-masked |
/// | a `URL` | its host and path, hash-masked; never its query |
/// | text (`String`, `Substring`) | redacted |
/// | an `NSError` and Foundation's error structs | domain and code, in clear; never `userInfo`, which holds paths |
/// | a collection | its element count: `[16]` |
/// | any other struct or class, a wrapper of 7.3 included | its type name |
///
/// A value is walked at most six levels deep. The unified log keeps two hidden values apart and joins the rest into one
/// redacted value (`UnifiedLogShape`), so privacy is only ever strengthened.
package enum LogCases {
    /// How deep a value is walked.
    static let depthLimit = 6

    /// The segments of `value`.
    static func segments(of value: Any?) -> [RenderedLogSegment] {
        var builder = LogCasesBuilder()
        if let value {
            builder.add(value, depth: 0)
        } else {
            builder.text("nil")
        }
        return builder.segments
    }

    /// The text of `value` with its hidden parts in full: what a `LogTap` hears of `\(cases: value)`.
    package static func fullText(of value: Any?) -> String {
        RenderedLogMessage(segments(of: value)).fullText
    }

    /// The text of `value` as the unified log shows it to a reader without the private data (`<private>`,
    /// `<mask.hash>`): what an export holds.
    package static func publicText(of value: Any?) -> String {
        RenderedLogMessage(segments(of: value)).publicText
    }
}

/// Builds the segments of one value.
private struct LogCasesBuilder {
    /// The segments so far, adjacent public text joined.
    private(set) var segments: [RenderedLogSegment] = []

    /// Appends public text.
    mutating func text(_ text: String) {
        if let last = segments.last, last.mask == .none {
            segments[segments.count - 1] = RenderedLogSegment(text: last.text + text, mask: .none)
        } else {
            segments.append(RenderedLogSegment(text: text, mask: .none))
        }
    }

    /// Appends a hidden value.
    mutating func hidden(_ text: String, _ mask: LogMask) {
        segments.append(RenderedLogSegment(text: text, mask: mask))
    }

    /// Appends `value` by the rules of `LogCases`.
    mutating func add(_ value: Any, depth: Int) {
        guard depth < LogCases.depthLimit else {
            text("...")
            return
        }
        if addKnown(value) {
            return
        }
        /// The value as reflection sees it.
        let mirror = Mirror(reflecting: value)
        switch mirror.displayStyle {
        case .enum:
            addCase(value, mirror: mirror, depth: depth)
        case .optional:
            /// The wrapped value, none for `nil`.
            let wrapped = mirror.children.map(\.value)
            if wrapped.isEmpty {
                text("nil")
            } else {
                add(wrapped[0], depth: depth + 1)
            }
        case .tuple:
            text("(")
            addFields(mirror, depth: depth)
            text(")")
        case .collection, .set, .dictionary:
            text("[\(mirror.children.count)]")
        default:
            text(String(describing: type(of: value)))
        }
    }

    /// Appends the values every rule names by type; whether `value` was one.
    private mutating func addKnown(_ value: Any) -> Bool {
        switch value {
        case let safe as any PublicLogValue:
            text(safe.description)
        case let identifier as any ByteIdentified:
            hidden(identifier.rawValue, .hashed)
        case let string as String:
            hidden(string, .redacted)
        case let substring as Substring:
            hidden(String(substring), .redacted)
        case let url as URL:
            hidden((url.host() ?? "") + url.path(percentEncoded: false), .hashed)
        default:
            return addError(value)
        }
        return true
    }

    /// Appends Foundation's errors by domain and code; whether `value` was one. An `NSError` instance is told apart by
    /// its type, since any Swift error casts to `NSError` by bridging.
    private mutating func addError(_ value: Any) -> Bool {
        if type(of: value) is NSError.Type, let error = value as? NSError {
            text("NSError(\(error.domain) \(error.code))")
        } else if let error = value as? CocoaError {
            text("CocoaError(\(error.code.rawValue))")
        } else if let error = value as? POSIXError {
            text("POSIXError(\(error.code.rawValue))")
        } else if let error = value as? URLError {
            text("URLError(\(error.code.rawValue))")
        } else {
            return false
        }
        return true
    }

    /// Appends an enum case: its name, and its payload when it has one. A case without a payload prints as itself,
    /// which only its case can decide; a value that customises its mirror shows its type name instead.
    private mutating func addCase(_ value: Any, mirror: Mirror, depth: Int) {
        guard let payload = mirror.children.first else {
            if value is any CustomReflectable {
                text(String(describing: type(of: value)))
            } else {
                text(String(describing: value))
            }
            return
        }
        text((payload.label ?? "case") + "(")
        let inner = Mirror(reflecting: payload.value)
        if inner.displayStyle == .tuple {
            addFields(inner, depth: depth + 1)
        } else {
            add(payload.value, depth: depth + 1)
        }
        text(")")
    }

    /// Appends the fields of a tuple, labelled where they have labels.
    private mutating func addFields(_ mirror: Mirror, depth: Int) {
        for (index, field) in mirror.children.enumerated() {
            if index > 0 {
                text(", ")
            }
            if let label = field.label, !label.hasPrefix(".") {
                text(label + ": ")
            }
            add(field.value, depth: depth + 1)
        }
    }
}
