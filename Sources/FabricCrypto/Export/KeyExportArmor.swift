/// Reads the armoured Base64 text of a key export in chunks of any size and yields the payload bytes.
///
/// Leading whitespace before the header line, line breaks (`\n` or `\r\n`) and spaces between Base64
/// characters, padded or unpadded Base64 and trailing whitespace after the footer are accepted, so files
/// written by nio (one long line, no padding) and by clients that wrap and pad both read. Anything else
/// fails with a typed error: a missing header, characters outside the Base64 alphabet, text after the
/// footer, or no footer at all.
struct ArmoredBase64Decoder {
    /// Where in the text the reader is.
    private var stage: Stage = .header(matched: 0)
    /// Base64 characters read but not yet decoded: fewer than four between calls, or everything since the
    /// last call once the padding started (decoded, with its padding rules, by `finish()`).
    private var pending: [UInt8] = []

    /// The bytes held between calls: the text not yet decoded (backbone 6.4, `KeyExportDecryptor.bufferedBytes`).
    var bufferedBytes: Int { pending.count }

    /// The reader's position in the armour.
    private enum Stage {
        /// Before or inside the header line; `matched` header bytes seen.
        case header(matched: Int)
        /// Between the armour lines.
        case body(Padding)
        /// Inside the footer line; `matched` footer bytes seen.
        case footer(matched: Int)
        /// After the footer: only whitespace may follow.
        case trailer
    }

    /// Whether the body has reached its padding.
    private enum Padding {
        /// No `=` seen yet.
        case none
        /// An `=` was seen; only more `=` may follow before the footer.
        case started
    }

    /// The payload bytes completed by `text`. Runs of Base64 between the armour lines are taken in bulk;
    /// only the armour, the padding and the footer go through `step` byte by byte.
    mutating func consume(_ text: [UInt8]) throws(KeyExportError) -> [UInt8] {
        var rest = text[...]
        while !rest.isEmpty {
            if case .body(.none) = stage {
                let stop = rest.firstIndex { $0 == UInt8(ascii: "-") || $0 == UInt8(ascii: "=") } ?? rest.endIndex
                pending.append(contentsOf: rest[..<stop].lazy.filter { !KeyExportFormat.isWhitespace($0) })
                rest = rest[stop...]
            }
            guard let byte = rest.popFirst() else {
                break
            }
            try step(byte)
        }
        guard case .body(.none) = stage else {
            return []
        }
        let complete = pending.count / 4 * 4
        let decoded = try Self.decode(Array(pending.prefix(complete)))
        pending.removeFirst(complete)
        return decoded
    }

    /// The last payload bytes; the footer must have been read.
    func finish() throws(KeyExportError) -> [UInt8] {
        switch stage {
        case .trailer: try Self.decode(pending)
        case .header: throw .missingHeader
        case .body, .footer: throw .malformedFooter
        }
    }

    /// Advances over one character of the text.
    private mutating func step(_ byte: UInt8) throws(KeyExportError) {
        switch stage {
        case .header(let matched):
            if matched == 0, KeyExportFormat.isWhitespace(byte) {
                return
            }
            guard KeyExportFormat.header.dropFirst(matched).first == byte else {
                throw .missingHeader
            }
            stage = matched + 1 == KeyExportFormat.header.count ? .body(.none) : .header(matched: matched + 1)
        case .body(let padding):
            try body(byte, padding: padding)
        case .footer(let matched):
            guard KeyExportFormat.footer.dropFirst(matched).first == byte else {
                throw .malformedFooter
            }
            stage = matched + 1 == KeyExportFormat.footer.count ? .trailer : .footer(matched: matched + 1)
        case .trailer:
            guard KeyExportFormat.isWhitespace(byte) else {
                throw .malformedFooter
            }
        }
    }

    /// One character between the armour lines: whitespace is skipped, `-` starts the footer, `=` starts the
    /// padding, and everything else is kept for decoding (where a character outside the alphabet fails).
    private mutating func body(_ byte: UInt8, padding: Padding) throws(KeyExportError) {
        switch (byte, padding) {
        case (_, _) where KeyExportFormat.isWhitespace(byte):
            return
        case (UInt8(ascii: "-"), _):
            stage = .footer(matched: 1)
        case (UInt8(ascii: "="), _):
            pending.append(byte)
            stage = .body(.started)
        case (_, .started):
            throw .invalidBase64
        case (_, .none):
            pending.append(byte)
        }
    }

    /// Decodes Base64 characters, padded or not.
    private static func decode(_ symbols: [UInt8]) throws(KeyExportError) -> [UInt8] {
        do {
            return try Base64Core.decode(symbols, padding: .optional)
        } catch {
            throw .invalidBase64
        }
    }
}

/// Writes payload bytes as padded Base64 in lines of 76 characters, keeping only an incomplete line between
/// calls.
struct Base64LineEncoder {
    /// Payload bytes not yet written (less than one line's worth).
    private var pending: [UInt8] = []

    /// Payload bytes per full line.
    private static let bytesPerLine = KeyExportFormat.lineLength / 4 * 3

    /// The complete lines that `bytes` finish, each ending with a line break.
    mutating func append(_ bytes: [UInt8]) -> [UInt8] {
        pending.append(contentsOf: bytes)
        let complete = pending.count / Self.bytesPerLine * Self.bytesPerLine
        let lines = stride(from: 0, to: complete, by: Self.bytesPerLine).flatMap { start -> [UInt8] in
            Base64Core.encode(Array(pending.dropFirst(start).prefix(Self.bytesPerLine))) + [0x0A]
        }
        pending.removeFirst(complete)
        return lines
    }

    /// The last, possibly short, line with `=` padding and a line break; nothing when no bytes are left.
    func finish() -> [UInt8] {
        guard !pending.isEmpty else {
            return []
        }
        let padding = (3 - pending.count % 3) % 3
        return Base64Core.encode(pending) + Array(repeating: UInt8(ascii: "="), count: padding) + [0x0A]
    }
}
