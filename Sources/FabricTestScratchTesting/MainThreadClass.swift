internal import FabricTestBeeps

/// The main thread's scheduling class in every test process (FabricTestBeeps' `FabricTestMainThread.h`): raised to
/// user-initiated as the bundle loads, in a process with the frontmost application's role, so an interface suite's main
/// thread stays above the compilers sharing the Mac instead of starving, and below the owner's frontmost app.
package enum MainThreadClass {
    /// Whether the main thread was raised to the user-initiated class as the bundle loaded.
    package static var raised: Bool {
        fabric_test_main_thread_raised() == 1
    }

    /// Whether the process was given the frontmost application's darwin role, without which the class is capped.
    package static var hasApplicationRole: Bool {
        fabric_test_process_role_result() == 0
    }

    /// Whether the system refused the role (a later macOS may): the process logged one line and runs at the default
    /// priority, as before.
    package static var roleRefused: Bool {
        fabric_test_process_role_result() > 0
    }

    /// The process's darwin role now: 1 is the frontmost application's (UI focal).
    package static var role: Int {
        Int(fabric_test_process_role())
    }

    /// Whether `FABRIC_TEST_MAIN_THREAD_QOS=default` left the main thread at the default class.
    package static var leftAtDefault: Bool {
        fabric_test_main_thread_raised() == -1
    }
}
