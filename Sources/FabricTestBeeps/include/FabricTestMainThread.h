// The main thread's scheduling class in every test process: user-initiated, in a process with the frontmost
// application's role, so the tests' main thread stays ahead of the compilers sharing the Mac and behind the owner's apps.
//
// A test bundle's main thread starts at the default class (scheduler priority 31), and a thread that keeps a processor
// busy decays: an interface suite's main thread, drawing for a minute, was seen at priority 11 (2026-11-13), far below
// the compilers that share the Mac, which start fresh at 23 to 25 every few seconds. So the interface shards starved
// at any load, and their main thread ran unlike the app's, whose main thread AppKit runs at the user-interactive class
// (about 47). As the bundle loads, a constructor gives the process the frontmost application's darwin role (xnu's
// private PRIO_DARWIN_ROLE, UI focal: without it the system caps every class above default, measured 2026-11-14) and
// the main thread the user-initiated class (`pthread_set_qos_class_self_np`, QOS_CLASS_USER_INITIATED, priority 37;
// neither needs privilege): above the compilers, below the owner's frontmost app at 47. The main thread is raised at
// once when the bundle loads on it, else as the main queue's first block. AppKit replaces the role when it makes the
// application, so in a process with AppKit the role is asked for again as `+[NSApplication sharedApplication]` first
// returns. A refused role is logged once and changes nothing else. FABRIC_TEST_MAIN_THREAD_QOS=default leaves both at the
// default, for a measurement.
// Linked into test bundles only (Package.swift's everyTestSupport), never into the app.
#ifndef FABRIC_TEST_MAIN_THREAD_H
#define FABRIC_TEST_MAIN_THREAD_H

/// What asking for the frontmost application's darwin role for this process returned: 0 granted, else the error
/// number; -1 when it was not asked (FABRIC_TEST_MAIN_THREAD_QOS=default, or before the bundle loaded). Without the role
/// every class above default is capped and the main thread runs no higher than a default thread.
int fabric_test_process_role_result(void);

/// The process's darwin role now (`getpriority`): 1 is the frontmost application's (UI focal), -1 when unreadable.
int fabric_test_process_role(void);

/// 1 once the main thread runs at the user-initiated class, 0 before, -1 when FABRIC_TEST_MAIN_THREAD_QOS=default
/// left it at the default, -2 when the system refused the class.
int fabric_test_main_thread_raised(void);

#endif
