/// Island file: unsafe is allowed here.
func read(_ pointer: UnsafePointer<UInt8>) -> UInt8 {
    unsafe pointer.pointee
}
