package import FabricJSON

/// Declared pixel size from `info.w` and `info.h`, kept apart from usable values (ES 1.5.5).
///
/// Event-supplied media metadata only reserves space; it never drives decoding or API parameters, so a
/// malformed declaration must be told apart from an absent one. The members of an `invalid` declaration
/// stay in the `extensions` of the info object, so re-encoding repeats them verbatim.
package enum DeclaredSize: Sendable, Hashable {
    /// Both sides are integers in `PixelSize.sideRange`.
    case valid(PixelSize)
    /// Present but unusable: a string, a float, zero, negative, above range, or only one side given.
    case invalid
    /// Neither side is given.
    case absent

    /// Reads the two sides from `fields`, taking them only when they form a valid size.
    package static func read(
        from fields: inout ContentFields, width: JSONKey = "w", height: JSONKey = "h"
    ) -> DeclaredSize {
        let sides = [fields.member(width), fields.member(height)].map { $0.flatMap { $0.isNull ? nil : $0 } }
        guard sides.contains(where: { $0 != nil }) else {
            return .absent
        }
        guard let widthView = sides[0], let heightView = sides[1],
            let widthValue = try? widthView.int64(), let heightValue = try? heightView.int64(),
            let widthPixels = Int(exactly: widthValue), let heightPixels = Int(exactly: heightValue),
            let size = try? PixelSize(width: widthPixels, height: heightPixels)
        else {
            return .invalid
        }
        fields.take(width, height)
        return .valid(size)
    }

    /// Writes `w` and `h` of a valid size; other declarations write nothing.
    package func write(into writer: inout ContentWriter, width: JSONKey = "w", height: JSONKey = "h") {
        guard case .valid(let size) = self else {
            return
        }
        writer.write(width, size.width)
        writer.write(height, size.height)
    }
}

/// Declared byte size from `info.size`.
package enum DeclaredByteCount: Sendable, Hashable {
    /// An integer in `0...2^53 − 1`.
    case valid(ByteCount)
    /// Present but not such an integer; the string `"123"` is invalid.
    case invalid
    /// Not given.
    case absent

    /// Reads `key` from `fields`, taking it only when it is a valid count.
    package static func read(from fields: inout ContentFields, key: JSONKey = "size") -> DeclaredByteCount {
        guard let member = fields.member(key), !member.isNull else {
            return .absent
        }
        guard let value = try? member.int64(), let count = try? ByteCount(value) else {
            return .invalid
        }
        fields.take(key)
        return .valid(count)
    }

    /// Writes the count when valid; other declarations write nothing.
    package func write(into writer: inout ContentWriter, key: JSONKey = "size") {
        guard case .valid(let count) = self else {
            return
        }
        writer.write(key, count.value)
    }
}

/// Declared duration from `info.duration`.
package enum DeclaredDuration: Sendable, Hashable {
    /// Integer milliseconds in `0...86,400,000`.
    case valid(MediaDuration)
    /// Present but unusable.
    case invalid
    /// Not given.
    case absent

    /// Reads `key` from `fields`, taking it only when it is a valid duration.
    package static func read(from fields: inout ContentFields, key: JSONKey = "duration") -> DeclaredDuration {
        guard let member = fields.member(key), !member.isNull else {
            return .absent
        }
        guard let value = try? member.int64(), let duration = try? MediaDuration(milliseconds: value) else {
            return .invalid
        }
        fields.take(key)
        return .valid(duration)
    }

    /// Writes the duration when valid; other declarations write nothing.
    package func write(into writer: inout ContentWriter, key: JSONKey = "duration") {
        guard case .valid(let duration) = self else {
            return
        }
        writer.write(key, duration.milliseconds)
    }
}

/// Declared `info.mimetype`; a hint for choosing a cell before bytes exist, never for decoding or for
/// deciding what to open (content sniffing decides, ES 1.5.4).
package enum DeclaredMimeType: Sendable, Hashable {
    /// A syntactically valid `type/subtype`.
    case hint(MIMEType)
    /// Present but not a MIME type.
    case invalid
    /// Not given.
    case absent

    /// Reads `key` from `fields`, taking it only when it is a valid MIME type.
    package static func read(from fields: inout ContentFields, key: JSONKey = "mimetype") -> DeclaredMimeType {
        guard let member = fields.member(key), !member.isNull else {
            return .absent
        }
        guard let text = try? member.string(), let mimeType = try? MIMEType(text) else {
            return .invalid
        }
        fields.take(key)
        return .hint(mimeType)
    }

    /// Writes the type when valid; other declarations write nothing.
    package func write(into writer: inout ContentWriter, key: JSONKey = "mimetype") {
        guard case .hint(let mimeType) = self else {
            return
        }
        writer.write(key, mimeType.rawValue)
    }
}
