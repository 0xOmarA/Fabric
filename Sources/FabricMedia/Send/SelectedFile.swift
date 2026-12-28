package import Foundation

/// A local file as it was when chosen. Neither its path nor its revision is
/// written into the saved draft or the outgoing message.
nonisolated package struct SelectedFile: Hashable, Sendable {
    package let url: URL
    package let revision: Revision?

    package init(_ url: URL) {
        self.url = url
        revision = Revision(url)
    }

    /// Read fresh attributes. URL resource values can outlive replacement at the same path.
    package var isCurrent: Bool { revision == Revision(url) }

    package struct Revision: Hashable, Sendable {
        private let volume: UInt64
        private let number: UInt64
        package let bytes: Int64
        private let modified: Date

        package init?(_ url: URL) {
            guard url.isFileURL, let info = try? FileManager.default.attributesOfItem(atPath: url.path(percentEncoded: false)),
                info[.type] as? FileAttributeType == .typeRegular,
                let volume = info[.systemNumber] as? NSNumber, let number = info[.systemFileNumber] as? NSNumber,
                let bytes = info[.size] as? NSNumber, let modified = info[.modificationDate] as? Date else { return nil }
            self.volume = volume.uint64Value
            self.number = number.uint64Value
            self.bytes = bytes.int64Value
            self.modified = modified
        }
    }
}
