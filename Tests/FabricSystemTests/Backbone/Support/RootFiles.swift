import CryptoKit
import FabricCore
import FabricNotify
import FabricTestDoubles
import Foundation

/// Files of a test root as the tests inspect and damage them while no host holds them.
enum RootFiles {
    /// The SHA-256 of each of `names` that exists in `directory`, by name: what "byte-identical" compares.
    static func digests(of names: [String], in directory: URL) throws -> [String: [UInt8]] {
        var digests: [String: [UInt8]] = [:]
        for name in names {
            let file = directory.appending(path: name, directoryHint: .notDirectory)
            guard FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) else {
                continue
            }
            digests[name] = Array(SHA256.hash(data: try Data(contentsOf: file)))
        }
        return digests
    }

    /// Flips every byte of `file` in each of `ranges` (inverts it), as a torn write or media damage would.
    static func flipBytes(of file: URL, in ranges: [Range<Int>]) throws {
        var bytes = try Data(contentsOf: file)
        for range in ranges {
            for index in range where index < bytes.count {
                bytes[index] = ~bytes[index]
            }
        }
        try bytes.write(to: file)
    }

    /// The names of the entries of `directory`, sorted; empty when it does not exist.
    static func entries(of directory: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: directory.path(percentEncoded: false))) ?? []).sorted()
    }
}

/// The adds of the root's shared notification center, as the tests read them from its journal.
struct NotificationJournal {
    /// The journal file.
    let file: URL

    /// Every add so far, oldest first.
    func adds() throws -> [PresenterRequest] {
        try SharedNotificationCenter(file: file).journal().compactMap { entry in
            guard case .add(let request, _, _) = entry else {
                return nil
            }
            return request
        }
    }

    /// The adds whose body contains `text` and that alert the user (a sound, or an active interruption): a re-alert
    /// shows as a second one.
    func alertingAdds(mentioning text: String) throws -> [PresenterRequest] {
        try adds().filter { request in request.content.body.contains(text) && Self.alerts(request) }
    }

    /// Whether an add alerts the user: a sound, or an active interruption.
    static func alerts(_ request: PresenterRequest) -> Bool {
        request.sound != .none || request.interruption == .active
    }
}
