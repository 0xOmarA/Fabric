internal import FabricAPI
import Foundation

extension MediaStorageFailure {
    /// Classifies a failed write in `directory` that carries no error of its own (a download's body file, a file that
    /// could not be created) by the free space of its volume, as FabricAPI's `FileWriteFailure.probe` does for every
    /// file write: `.full` below its threshold, else `.io`.
    static func probe(_ directory: URL) -> MediaStorageFailure {
        MediaStorageFailure(FileWriteFailure.probe(directory))
    }
}
