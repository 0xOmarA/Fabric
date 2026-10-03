/// Uses unsafe outside an island file.
func read(_ pointer: UnsafePointer<UInt8>) -> UInt8 {
    unsafe pointer.pointee
}
