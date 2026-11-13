// The crash file of a test copy (backbone 1.6.1): in a debug build of the tests channel, a fatal signal writes the
// crashing thread's stack to a file in the copy's data root and ends the process with an exit status of its own, so the
// copy never dies of the signal and macOS never makes a crash report of it or shows its Problem Reporter window.
#ifndef FABRIC_CRASH_FILE_H
#define FABRIC_CRASH_FILE_H

/// The exit status of a process the crash file ended: this base plus the signal's number (SIGSEGV 11 ends it with 107).
#define FABRIC_CRASH_FILE_EXIT_BASE 96

/// Installs the handlers for SIGSEGV, SIGBUS, SIGILL, SIGTRAP, SIGABRT, SIGFPE and SIGSYS, on an alternate stack for
/// the calling thread. Call it once, on the main thread, before anything else the role does. The file is
/// `$FABRIC_DATA_ROOT/crash-<role>-<pid>.txt`, written only when a signal arrives; the stack also goes to standard error.
/// Returns 0 once installed, -1 when installing failed. Debug builds only: a release build declares and defines nothing,
/// so the owner's app holds neither the handler nor its name.
#if DEBUG
int fabric_crash_file_install(void);

/// Stops the calling thread with the trap instruction, the hardware trap a Swift runtime trap executes, after unblocking
/// `SIGTRAP` on it: a real crash at a crash point's `trap` rule (`CrashPoints.trap(at:)`), delivered on whatever thread
/// reached the point, a cooperative pool thread included. It never returns, but is not declared `noreturn`: a caller's
/// call to it then stays a call, so the caller's frame (`CrashPoints.trap(at:)`) stays on the stack. Debug builds only.
void fabric_crash_file_trap(void);
#endif

#endif
