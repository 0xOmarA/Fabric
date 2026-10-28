package import FabricCore

/// FabricNet's name for FabricCore's `SystemSleep`, which moved to FabricCore/Time (backbone 3.7, CR-W13-19), so files
/// that import only FabricNet keep compiling while the clock packages migrate; C-DONE removes it.
package typealias SystemSleep = FabricCore.SystemSleep
