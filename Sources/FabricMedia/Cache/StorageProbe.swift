import Foundation

extension MediaStorageFailure {
    /// Free space below which a failed write in the media cache's volume is reported as a full disk.
    static let fullThreshold = 8 << 20

    /// Classifies a failed write in `directory` that carries no error of its own (a download's body file, a
    /// file that could not be created) by the free space of its volume: `.full` below `fullThreshold`, else
    /// `.io`. The nearest existing ancestor answers for a folder that does not exist yet.
    static func probe(_ directory: URL) -> MediaStorageFailure {
        let existing = sequence(first: directory.standardizedFileURL) { url in
            let parent = url.deletingLastPathComponent()
            return parent.path == url.path ? nil : parent
        }.first { FileManager.default.fileExists(atPath: $0.path(percentEncoded: false)) }
        guard let existing, let free = try? existing.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity
        else {
            return .io
        }
        return free < fullThreshold ? .full : .io
    }
}
