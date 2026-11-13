import Foundation

/// How an `open` of `RelayFileCalls` ended.
enum RelayOpen {
    /// The file is open on this descriptor.
    case opened(Int32)
    /// The call failed with this `errno`.
    case failed(errno: Int32)
}

/// The kind of file a status names.
enum RelayFileKind: Equatable {
    /// A regular file.
    case regular
    /// A folder, link, FIFO, socket or device.
    case other
}

/// One `stat` answer of `RelayFileCalls`, in plain values.
struct RelayFileStatus: Equatable {
    /// Whether it is a regular file.
    let kind: RelayFileKind
    /// The file system's device number (`st_dev`).
    let device: Int64
    /// The inode (`st_ino`).
    let inode: UInt64
    /// The size in bytes (`st_size`).
    let size: Int64
    /// The modification time in whole seconds since 1970.
    let modifiedSeconds: Int64
    /// The nanoseconds within that second.
    let modifiedNanoseconds: Int64

    /// The values of `info`.
    init(_ info: stat) {
        kind = info.st_mode & S_IFMT == S_IFREG ? .regular : .other
        device = Int64(info.st_dev)
        inode = UInt64(info.st_ino)
        size = Int64(info.st_size)
        modifiedSeconds = Int64(info.st_mtimespec.tv_sec)
        modifiedNanoseconds = Int64(info.st_mtimespec.tv_nsec)
    }
}
