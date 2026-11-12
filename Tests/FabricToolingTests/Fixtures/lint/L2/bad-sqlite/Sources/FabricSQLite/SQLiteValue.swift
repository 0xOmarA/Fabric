/// A file of the SQLite wrapper that is not one of its island files: unsafe is refused here.
func read(_ pointer: UnsafePointer<UInt8>) -> UInt8 {
    unsafe pointer.pointee
}
