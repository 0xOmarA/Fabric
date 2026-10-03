package import FabricCore

/// Writes a key export file one session at a time (spec "Key exports"; EI 1.31).
///
/// `e2ee.exportKeys` reads sessions page by page from reader snapshots, encodes each as
/// `ExportedSessionData` JSON and passes the bytes here; the writer frames them as a JSON array, encrypts
/// with AES-256-CTR, feeds the HMAC and returns the armoured Base64 lines completed so far, which the caller
/// appends to the file the user chose. Memory stays one page however many sessions there are
/// (matrix-rust-sdk#2914). PBKDF2 with 500,000 rounds runs once, in the initialiser.
///
/// ```swift
/// var writer = try KeyExportWriter(passphrase: passphrase)
/// for session in page { try file.write(try writer.write(session: sessionJSON)) }
/// try file.write(try writer.finish())
/// ```
package struct KeyExportWriter {
    /// The derived keys.
    private let keys: KeyExportKeys
    /// The file's payload header.
    private let header: KeyExportHeader
    /// HMAC over the payload written so far.
    private var hmac: StreamingHMAC
    /// Base64 lines waiting for their last bytes.
    private var encoder = Base64LineEncoder()
    /// Plaintext bytes encrypted so far.
    private var offset: UInt64 = 0
    /// How far the array has been written.
    private var progress: Progress = .notStarted

    /// How far the JSON array has been written.
    private enum Progress {
        /// Nothing written yet, not even the armour header.
        case notStarted
        /// The array is open and has no element.
        case open
        /// The array has at least one element.
        case hasElements
    }

    /// A writer with salt and IV from the system CSPRNG and 500,000 PBKDF2 rounds.
    package init(passphrase: Passphrase) throws(KeyExportError) {
        var generator = SystemRandomNumberGenerator()
        try self.init(passphrase: passphrase, rounds: KeyExportFormat.exportRounds, using: &generator)
    }

    /// A writer with salt and IV drawn from `generator` and the given round count (tests use small counts).
    package init(passphrase: Passphrase, rounds: Int, using generator: inout some RandomNumberGenerator)
        throws(KeyExportError)
    {
        let salt = RandomBytes.bytes(count: 16, using: &generator)
        let random = RandomBytes.bytes(count: AESBlock.length, using: &generator)
        do {
            header = KeyExportHeader(
                salt: salt, iv: try AESBlock(random.enumerated().map { $0.offset == 8 ? $0.element & 0x7F : $0.element }),
                rounds: try PBKDF2Rounds(rounds))
        } catch {
            throw .cipher(error)
        }
        keys = try KeyExportKeys(passphrase: SecretBytes(Array(passphrase.revealForAuthentication().utf8)), header: header)
        hmac = StreamingHMAC(key: keys.mac)
    }

    /// Adds one session's JSON object and returns the text completed by it.
    package mutating func write(session json: SecretBytes) throws(KeyExportError) -> [UInt8] {
        let opening = try start()
        let separator: [UInt8] =
            switch progress {
            case .hasElements: Array(",".utf8)
            case .notStarted, .open: []
            }
        progress = .hasElements
        return try json.withSecretBytes { bytes throws(KeyExportError) in
            opening + (try encrypt(separator + bytes))
        }
    }

    /// Closes the array and returns the rest of the file: the last ciphertext, the HMAC, the padding and the
    /// footer line.
    package mutating func finish() throws(KeyExportError) -> [UInt8] {
        let opening = try start()
        let closing = try encrypt(Array("]".utf8))
        let trailer = encoder.append(hmac.finalize()) + encoder.finish()
        return opening + closing + trailer + KeyExportFormat.footer + [0x0A]
    }

    /// The armour header line, the payload header and the opening bracket, the first time only.
    private mutating func start() throws(KeyExportError) -> [UInt8] {
        guard case .notStarted = progress else {
            return []
        }
        progress = .open
        hmac.update(header.bytes)
        let lines = encoder.append(header.bytes)
        return KeyExportFormat.header + [0x0A] + lines + (try encrypt(Array("[".utf8)))
    }

    /// Encrypts plaintext at the current offset, feeds the HMAC and returns completed lines.
    private mutating func encrypt(_ plaintext: [UInt8]) throws(KeyExportError) -> [UInt8] {
        let ciphertext: [UInt8]
        do {
            ciphertext = try AESCTR.apply(key: keys.aes, iv: header.iv, offset: offset, to: plaintext)
        } catch {
            throw .cipher(error)
        }
        let next = offset.addingReportingOverflow(UInt64(plaintext.count))
        guard !next.overflow else {
            throw .tooLarge
        }
        offset = next.partialValue
        hmac.update(ciphertext)
        return encoder.append(ciphertext)
    }
}
