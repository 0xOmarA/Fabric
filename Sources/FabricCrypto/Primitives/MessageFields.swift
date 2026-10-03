/// The key-value payload format of Olm and Megolm messages (`olm.md`, `megolm.md`), decoded with the same
/// rules as the protobuf decoder (prost) behind vodozemac, so Fabric accepts and rejects the same bytes
/// (C65, `malformedInputsAcceptRejectAgreeWithVodozemac`).
///
/// Those rules: fields may come in any order; a repeated field keeps its last value; unknown fields of
/// every wire type except the end-group marker are skipped; a missing field reads as empty bytes or zero
/// (the caller's length checks then refuse it); varints are at most ten bytes; a known field carrying the
/// wrong wire type is an error even when a later copy is right.
struct MessageFields {
    /// The last value seen for each field number.
    private let values: [UInt32: FieldValue]
    /// Every wire type seen for each field number.
    private let wireTypes: [UInt32: Set<WireType>]

    /// The deepest nesting of unknown groups the decoder skips (prost's recursion limit).
    private static let groupDepthLimit = 100

    /// Decodes a payload.
    init(decoding payload: ArraySlice<UInt8>) throws(FieldDecodingError) {
        var reader = FieldReader(bytes: payload)
        var values: [UInt32: FieldValue] = [:]
        var wireTypes: [UInt32: Set<WireType>] = [:]
        while !reader.isAtEnd {
            let key = try reader.key()
            wireTypes[key.field, default: []].insert(key.wireType)
            switch key.wireType {
            case .varint: values[key.field] = .varint(try reader.varint())
            case .lengthDelimited: values[key.field] = .bytes(try reader.lengthDelimited())
            case .fixed64: try reader.skip(8)
            case .fixed32: try reader.skip(4)
            case .startGroup: try reader.skipGroup(key.field, depth: 1, limit: Self.groupDepthLimit)
            case .endGroup: throw .unexpectedEndGroup
            }
        }
        self.values = values
        self.wireTypes = wireTypes
    }

    /// The bytes of a length-delimited field; empty when absent.
    func bytes(_ field: UInt32) throws(FieldDecodingError) -> [UInt8] {
        try check(field, expecting: .lengthDelimited)
        return switch values[field] {
        case .bytes(let bytes): bytes
        case .varint, nil: []
        }
    }

    /// The value of a varint field; zero when absent.
    func varint(_ field: UInt32) throws(FieldDecodingError) -> UInt64 {
        try check(field, expecting: .varint)
        return switch values[field] {
        case .varint(let value): value
        case .bytes, nil: 0
        }
    }

    /// Refuses a field that appeared with any other wire type.
    private func check(_ field: UInt32, expecting wireType: WireType) throws(FieldDecodingError) {
        guard (wireTypes[field] ?? []).subtracting([wireType]).isEmpty else {
            throw .wrongWireType(field: field)
        }
    }
}

/// Builds a payload in the field order libolm and vodozemac write.
struct FieldWriter {
    /// The bytes written so far.
    private(set) var bytes: [UInt8] = []

    /// Appends a length-delimited field.
    mutating func append(_ field: UInt32, bytes value: [UInt8]) {
        appendVarint(UInt64(field) << 3 | 2)
        appendVarint(UInt64(value.count))
        bytes.append(contentsOf: value)
    }

    /// Appends a varint field.
    mutating func append(_ field: UInt32, varint value: UInt64) {
        appendVarint(UInt64(field) << 3)
        appendVarint(value)
    }

    /// Appends the minimal varint encoding of `value`, seven bits per byte, least significant first.
    private mutating func appendVarint(_ value: UInt64) {
        let groups = sequence(first: value) { $0 >> 7 }.prefix { $0 != 0 }.map { UInt8($0 & 0x7F) }
        let digits = groups.isEmpty ? [UInt8(0)] : groups
        bytes.append(contentsOf: digits.dropLast().map { $0 | 0x80 } + [digits.last ?? 0])
    }
}

/// A decoded field value.
private enum FieldValue {
    /// A varint.
    case varint(UInt64)
    /// A length-delimited byte string.
    case bytes([UInt8])
}

/// The protobuf wire types.
private enum WireType: Hashable {
    /// Wire type 0.
    case varint
    /// Wire type 1.
    case fixed64
    /// Wire type 2.
    case lengthDelimited
    /// Wire type 3.
    case startGroup
    /// Wire type 4.
    case endGroup
    /// Wire type 5.
    case fixed32

    /// The wire type in the low three bits of a key; 6 and 7 do not exist.
    init(_ raw: UInt64) throws(FieldDecodingError) {
        switch raw {
        case 0: self = .varint
        case 1: self = .fixed64
        case 2: self = .lengthDelimited
        case 3: self = .startGroup
        case 4: self = .endGroup
        case 5: self = .fixed32
        default: throw .invalidWireType
        }
    }
}

/// A field key: field number and wire type.
private struct FieldKey {
    /// The field number, at least 1.
    let field: UInt32
    /// How the value is encoded.
    let wireType: WireType
}

/// A cursor over payload bytes.
private struct FieldReader {
    /// The payload.
    let bytes: ArraySlice<UInt8>
    /// The next unread position.
    private var position: Int

    /// A reader at the start of `bytes`.
    init(bytes: ArraySlice<UInt8>) {
        self.bytes = bytes
        position = bytes.startIndex
    }

    /// Whether every byte has been read.
    var isAtEnd: Bool { position >= bytes.endIndex }

    /// Reads a key; the field number must fit 32 bits and be at least 1.
    mutating func key() throws(FieldDecodingError) -> FieldKey {
        let raw = try varint()
        guard raw <= UInt64(UInt32.max) else {
            throw .invalidKey
        }
        let field = UInt32(truncatingIfNeeded: raw >> 3)
        guard field >= 1 else {
            throw .invalidKey
        }
        return FieldKey(field: field, wireType: try WireType(raw & 0x07))
    }

    /// Reads a varint of at most ten bytes whose tenth byte is 0 or 1.
    mutating func varint() throws(FieldDecodingError) -> UInt64 {
        var value: UInt64 = 0
        for shift in stride(from: 0, to: 70, by: 7) {
            guard position < bytes.endIndex else {
                throw .truncated
            }
            let byte = bytes[position]
            position += 1
            if shift == 63, byte > 1 {
                throw .varintOverflow
            }
            value |= UInt64(byte & 0x7F) << shift
            if byte < 0x80 {
                return value
            }
        }
        throw .varintOverflow
    }

    /// Reads a length and that many bytes.
    mutating func lengthDelimited() throws(FieldDecodingError) -> [UInt8] {
        let length = try varint()
        guard length <= UInt64(bytes.endIndex - position) else {
            throw .truncated
        }
        let end = position + Int(length)
        defer { position = end }
        return Array(bytes[position..<end])
    }

    /// Skips `count` bytes.
    mutating func skip(_ count: Int) throws(FieldDecodingError) {
        guard bytes.endIndex - position >= count else {
            throw .truncated
        }
        position += count
    }

    /// Skips the fields of an unknown group up to its matching end marker.
    mutating func skipGroup(_ field: UInt32, depth: Int, limit: Int) throws(FieldDecodingError) {
        guard depth <= limit else {
            throw .recursionLimit
        }
        while true {
            guard !isAtEnd else {
                throw .truncated
            }
            let key = try key()
            switch key.wireType {
            case .varint: _ = try varint()
            case .lengthDelimited: _ = try lengthDelimited()
            case .fixed64: try skip(8)
            case .fixed32: try skip(4)
            case .startGroup: try skipGroup(key.field, depth: depth + 1, limit: limit)
            case .endGroup:
                guard key.field == field else {
                    throw .unexpectedEndGroup
                }
                return
            }
        }
    }
}

/// Why a message payload does not decode.
enum FieldDecodingError: Error, Equatable {
    /// The payload ends inside a field.
    case truncated
    /// A varint longer than ten bytes or overflowing 64 bits.
    case varintOverflow
    /// A key whose field number is zero or does not fit 32 bits.
    case invalidKey
    /// Wire type 6 or 7.
    case invalidWireType
    /// An end-group marker without its start, or for another field.
    case unexpectedEndGroup
    /// Groups nested deeper than the decoder allows.
    case recursionLimit
    /// A known field encoded with the wrong wire type.
    case wrongWireType(field: UInt32)
}
