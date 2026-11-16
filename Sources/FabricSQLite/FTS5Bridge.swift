internal import SQLite3

/// Fabric's FTS5 extensions (search engine options 4.1, 4.5): the tokenizer `fabric` and the auxiliary function
/// `fabric_instances`, registered per connection with `SQLiteConnection.registerFabricText()`.
///
/// **The tokenizer `fabric`** does not cut words: the writer has already cut them (FabricSearch's analyser) and hands
/// FTS5 a column text that lists the tokens in position order, separated by U+001F (unit separator). A token whose
/// first byte is U+001D (group separator) sits at the same position as the token before it (`FTS5_TOKEN_COLOCATED`),
/// so a word's form, accented spelling or compound-part mark share the word's position. Every other token takes the
/// next position. Empty tokens are skipped. A query string is cut the same way, so `"a␟b"` is the phrase of `a` then `b`.
/// The tokenizer reads bytes only; U+001D and U+001F are ASCII, so they never occur inside another UTF-8 character.
///
/// **`fabric_instances(table)`** returns, for the current row of a MATCH, every matched token instance as 7 bytes:
/// the phrase number (UInt16, little-endian, in the order the phrases appear in the MATCH expression), the column
/// (UInt8) and the token position in that column (UInt32, little-endian). An empty blob when nothing matched (a row
/// matched only through `NOT`'s left side has instances of the left side only). FabricSearch decodes it
/// (`MatchInstances`) and computes grades and closeness in safe code.
///
/// Safety: every pointer FTS5 hands a callback is used only inside that callback; the tokenizer reads at most
/// `nText` bytes of `pText` and passes `xToken` sub-ranges of that same buffer; the auxiliary function writes its
/// result into a Swift array and hands SQLite a copy (`SQLITE_TRANSIENT`); the `fts5_api` pointer is obtained through
/// `sqlite3_bind_pointer` with the type string FTS5 documents and is used only during registration, which FTS5
/// copies (the tokenizer's function table and both names); the tokenizer instance pointer FTS5 hands back is a
/// constant that is never dereferenced.
enum FTS5Bridge {
    /// The name of the tokenizer.
    static let tokenizerName = "fabric"
    /// The name of the auxiliary function.
    static let instancesFunctionName = "fabric_instances"
    /// U+001F: separates tokens.
    static let separator: UInt8 = 0x1F
    /// U+001D: marks a token as sharing the previous token's position.
    static let colocated: UInt8 = 0x1D
    /// Bytes per instance in `fabric_instances`' result.
    static let instanceSize = 7
    /// The pointer type `SELECT fts5(?1)` expects (fts5.h): a static, NUL-terminated string.
    static let apiPointerType: StaticString = "fts5_api_ptr"

    /// Registers both extensions on `handle`.
    static func register(on handle: OpaquePointer) throws(SQLiteFailure) {
        let api = try unsafe fts5API(of: handle)
        var tokenizer = unsafe fts5_tokenizer(xCreate: fabricCreate, xDelete: fabricDelete, xTokenize: fabricTokenize)
        guard let createTokenizer = unsafe api.pointee.xCreateTokenizer else {
            throw SQLiteFailure(extendedCode: SQLITE_ERROR, systemError: .none, message: "FTS5 offers no tokenizer API")
        }
        let tokenizerStatus = unsafe createTokenizer(api, tokenizerName, nil, &tokenizer, nil)
        guard tokenizerStatus == SQLITE_OK else {
            throw unsafe SQLiteConnection.failure(of: handle, status: tokenizerStatus)
        }
        guard let createFunction = unsafe api.pointee.xCreateFunction else {
            throw SQLiteFailure(extendedCode: SQLITE_ERROR, systemError: .none, message: "FTS5 offers no function API")
        }
        let functionStatus = unsafe createFunction(api, instancesFunctionName, nil, fabricInstances, nil)
        guard functionStatus == SQLITE_OK else {
            throw unsafe SQLiteConnection.failure(of: handle, status: functionStatus)
        }
    }

    /// The connection's `fts5_api`, through `SELECT fts5(?1)` with a bound pointer (fts5.h, "Extending FTS5").
    private static func fts5API(of handle: OpaquePointer) throws(SQLiteFailure) -> UnsafeMutablePointer<fts5_api> {
        var statement: OpaquePointer?
        let prepared = unsafe sqlite3_prepare_v2(handle, "SELECT fts5(?1)", -1, &statement, nil)
        guard prepared == SQLITE_OK, let statement = unsafe statement else {
            throw unsafe SQLiteConnection.failure(of: handle, status: prepared)
        }
        defer { _ = unsafe sqlite3_finalize(statement) }
        var api: UnsafeMutablePointer<fts5_api>?
        let type = unsafe UnsafeRawPointer(apiPointerType.utf8Start).assumingMemoryBound(to: CChar.self)
        let stepped = withUnsafeMutablePointer(to: &api) { pointer in
            _ = unsafe sqlite3_bind_pointer(statement, 1, UnsafeMutableRawPointer(pointer), type, nil)
            return unsafe sqlite3_step(statement)
        }
        guard stepped == SQLITE_ROW || stepped == SQLITE_DONE, let api = unsafe api else {
            throw SQLiteFailure(extendedCode: SQLITE_ERROR, systemError: .none, message: "FTS5 is not available")
        }
        return unsafe api
    }
}

extension SQLiteConnection {
    /// Registers the tokenizer `fabric` and the function `fabric_instances` (`FTS5Bridge`) on this connection.
    ///
    /// Every connection that opens or attaches the search file calls it before any statement touches
    /// `search_text`: FTS5 looks the tokenizer up when it opens the table, and fails without it.
    package func registerFabricText() throws(SQLiteFailure) {
        let handle = try unsafe openHandle()
        try unsafe FTS5Bridge.register(on: handle)
    }
}

/// `xCreate`: no arguments are accepted, and no state is kept.
private func fabricCreate(
    _ context: UnsafeMutableRawPointer?, _ arguments: UnsafeMutablePointer<UnsafePointer<CChar>?>?, _ count: Int32,
    _ instance: UnsafeMutablePointer<OpaquePointer?>?
) -> Int32 {
    guard count == 0, let instance = unsafe instance else {
        return SQLITE_ERROR
    }
    // The instance FTS5 hands back to `xTokenize` and `xDelete`: a constant, never dereferenced, because the
    // tokenizer keeps no state.
    unsafe instance.pointee = unsafe OpaquePointer(bitPattern: 0x1)
    return SQLITE_OK
}

/// `xDelete`: nothing to release.
private func fabricDelete(_ instance: OpaquePointer?) {}

/// `xTokenize`: emits the U+001F-separated tokens of `text` in order, a token starting with U+001D at the previous
/// token's position.
private func fabricTokenize(
    _ instance: OpaquePointer?, _ context: UnsafeMutableRawPointer?, _ flags: Int32, _ text: UnsafePointer<CChar>?,
    _ length: Int32,
    _ emit: (@convention(c) (UnsafeMutableRawPointer?, Int32, UnsafePointer<CChar>?, Int32, Int32, Int32) -> Int32)?
) -> Int32 {
    guard let text = unsafe text, let emit = unsafe emit, length > 0 else {
        return SQLITE_OK
    }
    let bytes = unsafe UnsafeRawBufferPointer(start: UnsafeRawPointer(text), count: Int(length))
    var start = 0
    var index = 0
    while index <= bytes.count {
        if index == bytes.count || (unsafe bytes[index]) == FTS5Bridge.separator {
            var tokenStart = start
            var tokenFlags: Int32 = 0
            if tokenStart < index, unsafe bytes[tokenStart] == FTS5Bridge.colocated {
                tokenFlags = FTS5_TOKEN_COLOCATED
                tokenStart += 1
            }
            if tokenStart < index {
                let status = unsafe emit(
                    context, tokenFlags, text + tokenStart, Int32(index - tokenStart), Int32(tokenStart), Int32(index))
                guard status == SQLITE_OK else {
                    return status
                }
            }
            start = index + 1
        }
        index += 1
    }
    return SQLITE_OK
}

/// `fabric_instances(table)`: the current row's matched instances, 7 bytes each (`FTS5Bridge`).
private func fabricInstances(
    _ api: UnsafePointer<Fts5ExtensionApi>?, _ fts: OpaquePointer?, _ result: OpaquePointer?, _ count: Int32,
    _ values: UnsafeMutablePointer<OpaquePointer?>?
) {
    guard let api = unsafe api, let fts = unsafe fts, let result = unsafe result,
        let instanceCount = unsafe api.pointee.xInstCount, let instance = unsafe api.pointee.xInst
    else {
        unsafe sqlite3_result_error_code(result, SQLITE_MISUSE)
        return
    }
    var total: Int32 = 0
    let counted = unsafe instanceCount(fts, &total)
    guard counted == SQLITE_OK else {
        unsafe sqlite3_result_error_code(result, counted)
        return
    }
    var bytes: [UInt8] = []
    bytes.reserveCapacity(Int(total) * FTS5Bridge.instanceSize)
    for index in 0..<total {
        var phrase: Int32 = 0
        var column: Int32 = 0
        var offset: Int32 = 0
        let read = unsafe instance(fts, index, &phrase, &column, &offset)
        guard read == SQLITE_OK else {
            unsafe sqlite3_result_error_code(result, read)
            return
        }
        let phraseBits = UInt16(truncatingIfNeeded: phrase)
        let offsetBits = UInt32(truncatingIfNeeded: offset)
        bytes.append(UInt8(truncatingIfNeeded: phraseBits))
        bytes.append(UInt8(truncatingIfNeeded: phraseBits >> 8))
        bytes.append(UInt8(truncatingIfNeeded: column))
        bytes.append(UInt8(truncatingIfNeeded: offsetBits))
        bytes.append(UInt8(truncatingIfNeeded: offsetBits >> 8))
        bytes.append(UInt8(truncatingIfNeeded: offsetBits >> 16))
        bytes.append(UInt8(truncatingIfNeeded: offsetBits >> 24))
    }
    guard !bytes.isEmpty else {
        unsafe sqlite3_result_zeroblob(result, 0)
        return
    }
    let transient = unsafe unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    bytes.withUnsafeBytes { buffer in
        unsafe sqlite3_result_blob(result, buffer.baseAddress, Int32(buffer.count), transient)
    }
}
