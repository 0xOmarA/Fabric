package import FabricCore

/// The first pass of an import: checks a key export's HMAC before anything trusts its plaintext (spec "Key
/// exports"; EI 1.31).
///
/// `e2ee.importKeys` streams the file through `consume` in chunks of any size; once the 37-byte header is
/// read, PBKDF2 derives the keys (up to 10,000,000 rounds, so the job runs off the main thread) and the HMAC
/// runs over the rest. `finish()` returns the verified keys, with which `KeyExportDecryptor` reads the file
/// a second time; a wrong passphrase or an altered file is `badMac`, before a single session is decoded.
/// Two passes keep memory bounded by one chunk for files of any size (EI 1.33: a 300 MB import stays under
/// 150 MB above baseline).
///
/// ```swift
/// var verifier = KeyExportVerifier(passphrase: passphrase)
/// for chunk in file { try verifier.consume(chunk) }
/// let verified = try verifier.finish()
/// ```
package struct KeyExportVerifier {
    /// The passphrase's UTF-8 bytes.
    private let passphrase: SecretBytes
    /// The armour reader.
    private var armor = ArmoredBase64Decoder()
    /// The payload splitter.
    private var payload = KeyExportPayload()
    /// The keys and HMAC once the header is known.
    private var authentication: KeyExportAuthentication?

    /// A verifier for one file.
    package init(passphrase: Passphrase) {
        self.passphrase = SecretBytes(Array(passphrase.revealForAuthentication().utf8))
    }

    /// The file bytes the verifier holds between calls, in its armour reader and its payload splitter (backbone 6.4):
    /// at most one piece of text and the 32-byte trailer, whatever the file's size.
    package var bufferedBytes: Int {
        armor.bufferedBytes &+ payload.bufferedBytes
    }

    /// Reads the next chunk of the file's text.
    package mutating func consume(_ text: [UInt8]) throws(KeyExportError) {
        try absorb(try armor.consume(text))
    }

    /// Checks the HMAC and returns what the second pass needs.
    package mutating func finish() throws(KeyExportError) -> VerifiedKeyExport {
        try absorb(try armor.finish())
        let mac = try payload.finish()
        guard let authentication else {
            throw .truncated
        }
        guard ConstantTime.equal(authentication.hmac.finalize(), mac) == .equal else {
            throw .badMac
        }
        return VerifiedKeyExport(header: authentication.header, keys: authentication.keys, mac: mac)
    }

    /// Feeds payload bytes, deriving the keys when the header completes.
    private mutating func absorb(_ bytes: [UInt8]) throws(KeyExportError) {
        let pieces = payload.split(bytes)
        if let headerBytes = pieces.completedHeader {
            let header = try KeyExportHeader(headerBytes)
            authentication = KeyExportAuthentication(header: header, keys: try KeyExportKeys(passphrase: passphrase, header: header))
        }
        authentication?.hmac.update(pieces.body)
    }
}

/// The result of the first pass: the derived keys, the header and the HMAC that the second pass must find
/// again. Unloggable (backbone 7.3).
package struct VerifiedKeyExport: Sendable, CustomReflectable {
    /// The verified header.
    let header: KeyExportHeader
    /// The derived keys.
    let keys: KeyExportKeys
    /// The verified HMAC trailer.
    let mac: [UInt8]

    /// An empty mirror: reflection shows only the type name (backbone 7.3).
    package var customMirror: Mirror { Mirror(self, children: []) }
}

/// The second pass of an import: decrypts the verified file again and yields its sessions one JSON object
/// at a time (EI 1.31).
///
/// The HMAC is recomputed on the way, and `finish()` reports `changedSinceVerification` when the bytes
/// differ from the first pass (the file changed between the passes), so the import can discard what it
/// merged. Each yielded element is decoded independently by the caller with its own per-session outcome.
///
/// ```swift
/// var decryptor = KeyExportDecryptor(verified: verified)
/// for chunk in file { for element in try decryptor.decrypt(chunk) { importSession(element) } }
/// for element in try decryptor.finish() { importSession(element) }
/// ```
package struct KeyExportDecryptor {
    /// The first pass's result.
    private let verified: VerifiedKeyExport
    /// The armour reader.
    private var armor = ArmoredBase64Decoder()
    /// The payload splitter.
    private var payload = KeyExportPayload()
    /// The HMAC recomputed over this pass.
    private var hmac: StreamingHMAC
    /// Ciphertext bytes decrypted so far.
    private var offset: UInt64 = 0
    /// The JSON array splitter.
    private var splitter = KeyExportArraySplitter()

    /// A decryptor for a file verified by `KeyExportVerifier`.
    package init(verified: VerifiedKeyExport) {
        self.verified = verified
        hmac = StreamingHMAC(key: verified.keys.mac)
    }

    /// The file bytes the decryptor holds between calls, in its armour reader, its payload splitter and the partial
    /// array element (backbone 6.4): at most one piece of text, the 32-byte trailer and one session, whatever the file's
    /// size. `ImportKeysJob` meters it as `e2ee.keyExportReader`.
    package var bufferedBytes: Int {
        armor.bufferedBytes &+ payload.bufferedBytes &+ splitter.bufferedBytes
    }

    /// Decrypts the next chunk of the file's text and returns the sessions it completed.
    package mutating func decrypt(_ text: [UInt8]) throws(KeyExportError) -> [KeyExportElement] {
        try absorb(try armor.consume(text))
    }

    /// Decrypts the rest and checks that this pass read the verified bytes and a complete array.
    package mutating func finish() throws(KeyExportError) -> [KeyExportElement] {
        let elements = try absorb(try armor.finish())
        let mac = try payload.finish()
        guard ConstantTime.equal(hmac.finalize(), verified.mac) == .equal, ConstantTime.equal(mac, verified.mac) == .equal
        else {
            throw .changedSinceVerification
        }
        try splitter.finish()
        return elements
    }

    /// Feeds payload bytes: the header must equal the verified one, the body is decrypted and split.
    private mutating func absorb(_ bytes: [UInt8]) throws(KeyExportError) -> [KeyExportElement] {
        let pieces = payload.split(bytes)
        if let header = pieces.completedHeader {
            let headerBytes = header.byteArray
            guard headerBytes == verified.header.bytes else {
                throw .changedSinceVerification
            }
            hmac.update(headerBytes)
        }
        guard !pieces.body.isEmpty else {
            return []
        }
        hmac.update(pieces.body)
        var plaintext: [UInt8]
        do {
            plaintext = try AESCTR.apply(key: verified.keys.aes, iv: verified.header.iv, offset: offset, to: pieces.body)
        } catch {
            throw .cipher(error)
        }
        defer { plaintext.replaceSubrange(plaintext.indices, with: repeatElement(0, count: plaintext.count)) }
        let next = offset.addingReportingOverflow(UInt64(pieces.body.count))
        guard !next.overflow else {
            throw .tooLarge
        }
        offset = next.partialValue
        return try splitter.split(plaintext)
    }
}

/// One element of the exported JSON array.
package enum KeyExportElement: Sendable {
    /// The bytes of one element (an `ExportedSessionData` object when the file is well formed), for the
    /// caller to decode.
    case session(SecretBytes)
    /// An element larger than `KeyExportArraySplitter.maximumElementLength`; its bytes were not kept, and
    /// the import counts it as a failed session.
    case oversized(byteCount: Int)
}

/// The keys and running HMAC of the first pass.
private struct KeyExportAuthentication {
    /// The parsed header.
    let header: KeyExportHeader
    /// The derived keys.
    let keys: KeyExportKeys
    /// HMAC over the header and the ciphertext so far.
    var hmac: StreamingHMAC

    /// Starts the HMAC over the header bytes.
    init(header: KeyExportHeader, keys: KeyExportKeys) {
        self.header = header
        self.keys = keys
        hmac = StreamingHMAC(key: keys.mac)
        hmac.update(header.bytes)
    }
}

/// Splits the payload stream into its header, its ciphertext and the HMAC trailer, which is known only at
/// the end: the last 32 bytes seen are always held back.
private struct KeyExportPayload {
    /// Header bytes collected so far.
    private var header: [UInt8] = []
    /// The last bytes seen after the header, at most 32 between calls.
    private var tail: [UInt8] = []

    /// What one call released.
    struct Pieces {
        /// The 37 header bytes, in the call that completed them.
        let completedHeader: KeyExportHeaderBytes?
        /// Ciphertext bytes now known not to be part of the trailer.
        let body: [UInt8]
    }

    /// The header and trailer bytes held between calls.
    var bufferedBytes: Int { header.count &+ tail.count }

    /// Takes payload bytes and releases what is certain.
    mutating func split(_ bytes: [UInt8]) -> Pieces {
        let missing = KeyExportFormat.payloadHeaderLength - header.count
        let wasComplete = missing <= 0
        header.append(contentsOf: bytes.prefix(max(missing, 0)))
        tail.append(contentsOf: bytes.dropFirst(max(missing, 0)))
        let releasable = max(tail.count - KeyExportFormat.macLength, 0)
        let body = Array(tail.prefix(releasable))
        tail.removeFirst(releasable)
        let completed = wasComplete ? nil : KeyExportHeaderBytes(exactly: header)
        return Pieces(completedHeader: completed, body: body)
    }

    /// The HMAC trailer; the payload must hold a header and 32 more bytes.
    func finish() throws(KeyExportError) -> [UInt8] {
        guard header.count == KeyExportFormat.payloadHeaderLength, tail.count == KeyExportFormat.macLength else {
            throw .truncated
        }
        return tail
    }
}
