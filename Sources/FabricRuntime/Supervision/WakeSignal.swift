package import FabricCore

/// The runtime's name for FabricCore's tracked `WakeSignal`, which moved to FabricCore/Time (backbone 3.7, CR-W13-19), so
/// files that import only FabricRuntime keep compiling while the clock packages migrate; C-DONE removes it.
package typealias WakeSignal = FabricCore.WakeSignal
