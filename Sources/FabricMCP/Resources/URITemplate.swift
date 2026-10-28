/// A resource URI template (agent access 9): RFC 6570 simple expansion for path variables (`{account}`) and form-style
/// query expansion (`{?after}`). Fabric builds every URI by expansion, which percent-encodes every byte outside RFC
/// 3986's unreserved set with upper-case hex, and reads every URI by matching and decoding, so an equivalent encoding
/// (lower-case hex, characters a client left unencoded) names the same resource once it is expanded again.
package struct URITemplate: Sendable, Hashable {
    /// The template text as listed (`uriTemplate`).
    package let text: String
    /// The parsed parts.
    private let parts: [Part]

    /// One part of a template.
    private enum Part: Sendable, Hashable {
        /// Literal text.
        case literal(String)
        /// A path variable.
        case variable(String, VariableRule)
        /// Optional query variables (`{?a,b}`).
        case query([String])
    }

    /// Parses a template; `rules` constrains path variables by name (room IDs only start with `!`).
    package init(_ text: String, rules: [String: VariableRule] = [:]) throws(URITemplateFault) {
        var parts: [Part] = []
        var rest = Substring(text)
        while let open = rest.firstIndex(of: "{") {
            if open > rest.startIndex {
                parts.append(.literal(String(rest[..<open])))
            }
            guard let close = rest[open...].firstIndex(of: "}") else {
                throw .malformed
            }
            let expression = rest[rest.index(after: open)..<close]
            if expression.hasPrefix("?") {
                parts.append(.query(expression.dropFirst().split(separator: ",").map(String.init)))
            } else {
                guard !expression.isEmpty, expression.allSatisfy({ $0.isLetter || $0 == "_" }) else {
                    throw .malformed
                }
                parts.append(.variable(String(expression), rules[String(expression)] ?? .any))
            }
            rest = rest[rest.index(after: close)...]
        }
        if !rest.isEmpty {
            parts.append(.literal(String(rest)))
        }
        self.text = text
        self.parts = parts
    }

    /// The URI for these values: every path variable must be given and pass its rule; query variables are optional.
    package func expand(_ values: [String: String]) throws(URITemplateFault) -> String {
        var uri = ""
        for part in parts {
            switch part {
            case .literal(let literal):
                uri += literal
            case .variable(let name, let rule):
                guard let value = values[name] else {
                    throw .missingVariable
                }
                guard rule.accepts(value) else {
                    throw .refusedValue
                }
                uri += Self.percentEncode(value)
            case .query(let names):
                let present = names.compactMap { name in values[name].map { name + "=" + Self.percentEncode($0) } }
                if !present.isEmpty {
                    uri += "?" + present.joined(separator: "&")
                }
            }
        }
        return uri
    }

    /// The values a URI binds, decoded; a URI that is not of this template, or a value a rule refuses, is refused.
    package func match(_ uri: String) throws(URITemplateFault) -> [String: String] {
        var values: [String: String] = [:]
        var rest = Substring(uri)
        for (index, part) in parts.enumerated() {
            switch part {
            case .literal(let literal):
                guard rest.hasPrefix(literal) else {
                    throw .noMatch
                }
                rest = rest.dropFirst(literal.count)
            case .variable(let name, let rule):
                let stop = Self.stopCharacter(after: index, in: parts)
                let end = rest.firstIndex { $0 == "?" || $0 == "#" || $0 == stop } ?? rest.endIndex
                let value = try Self.percentDecode(rest[..<end])
                guard !value.isEmpty, !value.contains("/"), rule.accepts(value) else {
                    throw .refusedValue
                }
                values[name] = value
                rest = rest[end...]
            case .query(let names):
                guard !rest.isEmpty else {
                    continue
                }
                guard rest.hasPrefix("?") else {
                    throw .noMatch
                }
                for pair in rest.dropFirst().split(separator: "&") {
                    let halves = pair.split(separator: "=", maxSplits: 1)
                    guard halves.count == 2, names.contains(String(halves[0])), values[String(halves[0])] == nil else {
                        throw .noMatch
                    }
                    values[String(halves[0])] = try Self.percentDecode(halves[1])
                }
                rest = rest[rest.endIndex...]
            }
        }
        guard rest.isEmpty else {
            throw .noMatch
        }
        return values
    }

    /// The canonical form of a URI of this template: matched, decoded and expanded again.
    package func canonical(_ uri: String) throws(URITemplateFault) -> String {
        try expand(try match(uri))
    }

    /// The literal character that ends the variable at `index`, when the next part is a literal.
    private static func stopCharacter(after index: Int, in parts: [Part]) -> Character? {
        guard index + 1 < parts.count, case .literal(let literal) = parts[index + 1] else {
            return nil
        }
        return literal.first
    }

    /// RFC 6570 simple expansion of one value: unreserved characters as they are, every other UTF-8 byte as `%XX`.
    package static func percentEncode(_ value: String) -> String {
        var encoded = ""
        for byte in value.utf8 {
            if (0x41...0x5A).contains(byte) || (0x61...0x7A).contains(byte) || (0x30...0x39).contains(byte)
                || byte == 0x2D || byte == 0x2E || byte == 0x5F || byte == 0x7E
            {
                encoded.unicodeScalars.append(Unicode.Scalar(byte))
            } else {
                encoded += "%" + String(byte >> 4, radix: 16, uppercase: true) + String(byte & 0x0F, radix: 16, uppercase: true)
            }
        }
        return encoded
    }

    /// Decodes `%XX` in either case; other characters stand for themselves; the result must be UTF-8.
    private static func percentDecode(_ text: Substring) throws(URITemplateFault) -> String {
        var bytes: [UInt8] = []
        var iterator = Array(text.utf8).makeIterator()
        while let byte = iterator.next() {
            guard byte == 0x25 else {
                bytes.append(byte)
                continue
            }
            guard let high = iterator.next().flatMap(Self.hexValue), let low = iterator.next().flatMap(Self.hexValue) else {
                throw .malformed
            }
            bytes.append(high << 4 | low)
        }
        guard let value = String(validating: bytes, as: UTF8.self) else {
            throw .malformed
        }
        return value
    }

    /// The value of one hex digit.
    private static func hexValue(_ byte: UInt8) -> UInt8? {
        switch byte {
        case 0x30...0x39: byte - 0x30
        case 0x41...0x46: byte - 0x41 + 10
        case 0x61...0x66: byte - 0x61 + 10
        default: nil
        }
    }
}

/// What a path variable may hold.
package enum VariableRule: Sendable, Hashable {
    /// Any non-empty value without `/`.
    case any
    /// A value that starts with this sigil (`!` for room IDs, so an alias is refused, `@` for user IDs).
    case sigil(Character)

    /// Whether the value is allowed.
    func accepts(_ value: String) -> Bool {
        switch self {
        case .any: !value.isEmpty
        case .sigil(let sigil): value.first == sigil && value.count > 1
        }
    }
}

/// Why a template or URI was refused.
package enum URITemplateFault: Error, Sendable, Equatable {
    /// The template or an encoding is malformed.
    case malformed
    /// A path variable has no value.
    case missingVariable
    /// A value its rule refuses.
    case refusedValue
    /// The URI is not of this template.
    case noMatch
}
