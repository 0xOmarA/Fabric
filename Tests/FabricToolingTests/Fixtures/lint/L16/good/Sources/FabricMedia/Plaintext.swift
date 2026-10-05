import Foundation

/// Production code may use the temporary folder (decrypted attachments live there in the app).
enum Plaintext {
    static let root = FileManager.default.temporaryDirectory
    static let legacy = NSTemporaryDirectory()
}
