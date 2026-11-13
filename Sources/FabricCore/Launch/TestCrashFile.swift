#if DEBUG
    internal import FabricCrashFile
#endif

/// The crash file of a test copy (backbone 1.6.1): in a debug build of the tests channel, a fatal signal writes the
/// crashing thread's stack to `crash-<role>-<pid>.txt` in the copy's data root and to standard error, and ends the
/// process with exit status 96 plus the signal (`FabricCrashFile`). The process never dies of the signal, so macOS makes
/// no crash report of it and shows no Problem Reporter window on the screen of the person at the Mac; the acceptance
/// runner reads the file and fails the row with "the app crashed".
///
/// A release build, the owner's, compiles none of it: this function is empty there and `FabricCrashFile` compiles to
/// nothing, so a crash of the real app is the system's, with its normal report. A debug build of a real channel installs
/// nothing either.
///
/// ```swift
/// TestCrashFile.installInTestsChannel()   // the first statement of AppRole.run() and AgentRole.run()
/// ```
package enum TestCrashFile {
    /// Installs the handlers when this is a debug build of the tests channel; otherwise does nothing.
    package static func installInTestsChannel() {
        #if DEBUG
            guard BuildIdentity.channel == .tests else {
                return
            }
            if fabric_crash_file_install() != 0 {
                Log.launch.error("the test copy's crash file could not be installed")
            }
        #endif
    }
}
