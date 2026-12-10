internal import Foundation
internal import SQLite3

/// A locale-independent key for indexed names. The bytes sort case-insensitively, with decimal runs in numeric order.
/// A terminator sorts before a longer name with the same prefix, and leaves room for a stable ID after the name.
enum NaturalNameKey {
    static func bytes(for name: String) -> [UInt8] {
        let folded = name.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "und"))
        let input = Array(folded.precomposedStringWithCanonicalMapping.utf8)
        var result: [UInt8] = []
        result.reserveCapacity(input.count + 2)
        var index = 0
        while index < input.count {
            let byte = input[index]
            if (48...57).contains(byte) {
                let start = index
                while index < input.count, (48...57).contains(input[index]) { index += 1 }
                let significant = input[start..<index].firstIndex(where: { $0 != 48 }) ?? (index - 1)
                let count = UInt32(index - significant)
                result.append(48)
                for shift in [24, 16, 8, 0] { result.append(UInt8(truncatingIfNeeded: count >> shift)) }
                result.append(contentsOf: input[significant..<index])
            } else {
                result.append(byte)
                if byte == 0 { result.append(255) }
                index += 1
            }
        }
        result += [0, 0]
        return result
    }

    /// SQLite owns the value until this callback returns. SQLITE_TRANSIENT copies the result before the buffer ends.
    static func register(on handle: OpaquePointer) -> Int32 {
        unsafe sqlite3_create_function_v2(
            handle, "fabric_natural_name_key", 1, SQLITE_UTF8 | SQLITE_DETERMINISTIC | SQLITE_INNOCUOUS, nil,
            { context, _, values in
                guard let value = unsafe values?.pointee, let characters = unsafe sqlite3_value_text(value) else {
                    unsafe sqlite3_result_null(context)
                    return
                }
                let count = Int(unsafe sqlite3_value_bytes(value))
                let name = unsafe String(decoding: UnsafeBufferPointer(start: characters, count: count), as: UTF8.self)
                NaturalNameKey.bytes(for: name).withUnsafeBytes { bytes in
                    let transient = unsafe unsafeBitCast(-1, to: sqlite3_destructor_type.self)
                    unsafe sqlite3_result_blob64(context, bytes.baseAddress, UInt64(bytes.count), transient)
                }
            }, nil, nil, nil)
    }
}
