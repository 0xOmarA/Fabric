internal import FabricCore

/// Splits the decrypted JSON array of a key export into its elements as the plaintext streams in, so an
/// import holds one session at a time instead of the whole array (EI 1.31, 1.33).
///
/// Only the array's structure is checked here: an opening bracket, elements separated by commas, a closing
/// bracket and nothing after it but whitespace. Inside an element, brackets and braces are counted outside
/// strings and escapes are followed, which is enough to find where it ends; whether the element is valid
/// JSON and a valid session is the caller's per-session decision. An element longer than
/// `maximumElementLength` is reported as `oversized` without keeping its bytes.
struct KeyExportArraySplitter {
    /// Where in the array the splitter is.
    private var stage: Stage = .beforeArray
    /// The bytes of the element being read.
    private var element: [UInt8] = []
    /// The length of the element being read, also past the kept limit.
    private var elementLength = 0
    /// Bracket and brace depth inside the element.
    private var depth = 0
    /// Whether the element is inside a string, and after a backslash there.
    private var lexical: Lexical = .structure

    /// The bytes held between calls: the element being read (backbone 6.4).
    var bufferedBytes: Int { element.count }

    /// The largest element kept: far above any real session (about 600 bytes).
    static let maximumElementLength = 1 << 20

    /// The splitter's position in the array.
    private enum Stage {
        /// Before the opening bracket.
        case beforeArray
        /// After the opening bracket: an element or the closing bracket may follow.
        case firstElementOrEnd
        /// After a comma: an element must follow.
        case element
        /// Inside an element.
        case inElement
        /// After an element: a comma or the closing bracket must follow.
        case afterElement
        /// After the closing bracket.
        case done
    }

    /// The lexical state inside an element.
    private enum Lexical {
        /// Outside strings.
        case structure
        /// Inside a string.
        case string
        /// Inside a string, right after a backslash.
        case escape
    }

    /// The elements completed by the next plaintext bytes.
    ///
    /// Inside a string, everything up to the next quote or backslash is kept in one step, so the long
    /// Base64 strings of a session cost one search instead of a state transition per byte.
    mutating func split(_ plaintext: [UInt8]) throws(KeyExportError) -> [KeyExportElement] {
        var completed: [KeyExportElement] = []
        var rest = plaintext[...]
        while !rest.isEmpty {
            if case .inElement = stage, case .string = lexical {
                let stop = rest.firstIndex { $0 == UInt8(ascii: "\"") || $0 == UInt8(ascii: "\\") } ?? rest.endIndex
                keep(rest[..<stop])
                rest = rest[stop...]
            }
            guard let byte = rest.popFirst() else {
                break
            }
            if let finished = try step(byte) {
                completed.append(finished)
            }
        }
        return completed
    }

    /// Checks that the array was closed.
    func finish() throws(KeyExportError) {
        guard case .done = stage else {
            throw .malformedPlaintext
        }
    }

    /// Advances over one byte, returning an element it completed.
    private mutating func step(_ byte: UInt8) throws(KeyExportError) -> KeyExportElement? {
        let whitespace = KeyExportFormat.isWhitespace(byte)
        switch stage {
        case .beforeArray:
            guard whitespace || byte == UInt8(ascii: "[") else {
                throw .malformedPlaintext
            }
            stage = whitespace ? .beforeArray : .firstElementOrEnd
            return nil
        case .firstElementOrEnd where byte == UInt8(ascii: "]"):
            stage = .done
            return nil
        case .firstElementOrEnd, .element:
            guard !whitespace else {
                return nil
            }
            guard byte != UInt8(ascii: "]"), byte != UInt8(ascii: ",") else {
                throw .malformedPlaintext
            }
            stage = .inElement
            return inElement(byte)
        case .inElement:
            return inElement(byte)
        case .afterElement:
            switch byte {
            case _ where whitespace: break
            case UInt8(ascii: ","): stage = .element
            case UInt8(ascii: "]"): stage = .done
            default: throw .malformedPlaintext
            }
            return nil
        case .done:
            guard whitespace else {
                throw .malformedPlaintext
            }
            return nil
        }
    }

    /// One byte of an element; returns the element when this byte ends it.
    private mutating func inElement(_ byte: UInt8) -> KeyExportElement? {
        switch (lexical, byte) {
        case (.escape, _):
            lexical = .string
        case (.string, UInt8(ascii: "\\")):
            lexical = .escape
        case (.string, UInt8(ascii: "\"")), (.structure, UInt8(ascii: "\"")):
            lexical = lexical == .string ? .structure : .string
        case (.string, _):
            break
        case (.structure, UInt8(ascii: "{")), (.structure, UInt8(ascii: "[")):
            depth += 1
        case (.structure, UInt8(ascii: "}")) where depth > 0, (.structure, UInt8(ascii: "]")) where depth > 0:
            depth -= 1
            if depth == 0 {
                keep(byte)
                stage = .afterElement
                return emit()
            }
        case (.structure, UInt8(ascii: "]")):
            stage = .done
            return emit()
        case (.structure, UInt8(ascii: ",")) where depth == 0:
            stage = .element
            return emit()
        case (.structure, _) where depth == 0 && KeyExportFormat.isWhitespace(byte):
            stage = .afterElement
            return emit()
        case (.structure, _):
            break
        }
        keep(byte)
        return nil
    }

    /// Appends a byte to the element while it is within the limit.
    private mutating func keep(_ byte: UInt8) {
        keep(CollectionOfOne(byte))
    }

    /// Appends bytes to the element, as far as the limit allows; the length counts them all.
    private mutating func keep(_ bytes: some Collection<UInt8>) {
        element.append(contentsOf: bytes.prefix(max(Self.maximumElementLength - elementLength, 0)))
        elementLength += bytes.count
    }

    /// The finished element, and a reset for the next one.
    private mutating func emit() -> KeyExportElement {
        defer {
            element.replaceSubrange(element.indices, with: repeatElement(0, count: element.count))
            element = []
            elementLength = 0
            depth = 0
            lexical = .structure
        }
        return elementLength > Self.maximumElementLength ? .oversized(byteCount: elementLength) : .session(SecretBytes(element))
    }
}
