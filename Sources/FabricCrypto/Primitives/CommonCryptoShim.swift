internal import CommonCrypto

/// The unsafe island of BB 1.6 for AES-256 and PBKDF2: CommonCrypto takes raw pointers and nothing in
/// CryptoKit offers AES-CBC, raw AES-CTR or PBKDF2.
///
/// Every function takes and returns arrays, so pointers never leave this file; length rules are checked by
/// the safe callers in `AES.swift` before a call reaches here. A status other than success, or a short
/// output, is `CipherError.commonCrypto` with the status.
///
/// Safety: every pointer comes from `withUnsafeBytes` of a Swift array and goes to CommonCrypto with that array's own
/// count, every output array is allocated at the full size the call may write before it runs, and no pointer outlives
/// its closure.
enum CommonCryptoShim {
    /// AES-256-CBC over whole blocks without padding (the callers pad and unpad strictly themselves).
    static func cbc(_ direction: CipherDirection, key: [UInt8], iv: [UInt8], input: [UInt8])
        throws(CipherError) -> [UInt8]
    {
        var output = [UInt8](repeating: 0, count: input.count)
        var moved = 0
        let operation = CCOperation(direction == .encrypt ? kCCEncrypt : kCCDecrypt)
        let status = key.withUnsafeBytes { keyBuffer in
            iv.withUnsafeBytes { ivBuffer in
                input.withUnsafeBytes { inputBuffer in
                    output.withUnsafeMutableBytes { outputBuffer in
                        unsafe CCCrypt(
                            operation, CCAlgorithm(kCCAlgorithmAES), CCOptions(0), keyBuffer.baseAddress,
                            keyBuffer.count, ivBuffer.baseAddress, inputBuffer.baseAddress, inputBuffer.count,
                            outputBuffer.baseAddress, outputBuffer.count, &moved)
                    }
                }
            }
        }
        guard status == kCCSuccess, moved == input.count else {
            throw .commonCrypto(status)
        }
        return output
    }

    /// AES-256-CTR with a 128-bit big-endian counter starting at `counter`.
    static func ctr(key: [UInt8], counter: [UInt8], input: [UInt8]) throws(CipherError) -> [UInt8] {
        var cryptor: CCCryptorRef?
        let created = key.withUnsafeBytes { keyBuffer in
            counter.withUnsafeBytes { counterBuffer in
                unsafe CCCryptorCreateWithMode(
                    CCOperation(kCCEncrypt), CCMode(kCCModeCTR), CCAlgorithm(kCCAlgorithmAES), CCPadding(ccNoPadding),
                    counterBuffer.baseAddress, keyBuffer.baseAddress, keyBuffer.count, nil, 0, 0,
                    CCModeOptions(kCCModeOptionCTR_BE), &cryptor)
            }
        }
        guard created == kCCSuccess, let cryptor = unsafe cryptor else {
            throw .commonCrypto(created)
        }
        defer { _ = unsafe CCCryptorRelease(cryptor) }
        var output = [UInt8](repeating: 0, count: input.count)
        var moved = 0
        let status = input.withUnsafeBytes { inputBuffer in
            output.withUnsafeMutableBytes { outputBuffer in
                unsafe CCCryptorUpdate(
                    cryptor, inputBuffer.baseAddress, inputBuffer.count, outputBuffer.baseAddress, outputBuffer.count,
                    &moved)
            }
        }
        guard status == kCCSuccess, moved == input.count else {
            throw .commonCrypto(status)
        }
        return output
    }

    /// PBKDF2 with HMAC-SHA-512.
    static func pbkdf2SHA512(password: [UInt8], salt: [UInt8], rounds: UInt32, length: Int)
        throws(CipherError) -> [UInt8]
    {
        var output = [UInt8](repeating: 0, count: length)
        let status = password.withUnsafeBytes { passwordBuffer in
            salt.withUnsafeBytes { saltBuffer in
                output.withUnsafeMutableBytes { outputBuffer in
                    unsafe CCKeyDerivationPBKDF(
                        CCPBKDFAlgorithm(kCCPBKDF2), passwordBuffer.baseAddress?.assumingMemoryBound(to: CChar.self),
                        passwordBuffer.count, saltBuffer.baseAddress?.assumingMemoryBound(to: UInt8.self),
                        saltBuffer.count, CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA512), rounds,
                        outputBuffer.baseAddress?.assumingMemoryBound(to: UInt8.self), outputBuffer.count)
                }
            }
        }
        guard status == kCCSuccess else {
            throw .commonCrypto(status)
        }
        return output
    }
}

/// Which way a block cipher runs.
enum CipherDirection: Equatable {
    /// Plaintext to ciphertext.
    case encrypt
    /// Ciphertext to plaintext.
    case decrypt
}
