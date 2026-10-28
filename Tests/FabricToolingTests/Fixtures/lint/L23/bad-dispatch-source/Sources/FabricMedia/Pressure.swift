import Dispatch

/// Watches memory pressure.
func watchPressure(_ react: @escaping @Sendable () -> Void) -> any DispatchSourceMemoryPressure {
    let source = DispatchSource.makeMemoryPressureSource(eventMask: .warning, queue: .main)
    source.setEventHandler { react() }
    source.setCancelHandler {}
    source.setRegistrationHandler {}
    source.resume()
    return source
}
