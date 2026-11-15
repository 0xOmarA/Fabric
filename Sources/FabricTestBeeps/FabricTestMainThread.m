// The main thread's scheduling class in every test process (see FabricTestMainThread.h). AppKit is reached through the
// Objective-C runtime alone, as in the window guard, so a test process without AppKit installs only the class.
#import <Foundation/Foundation.h>
#import <dispatch/dispatch.h>
#import <errno.h>
#import <objc/runtime.h>
#import <pthread.h>
#import <pthread/qos.h>
#import <stdatomic.h>
#import <stdbool.h>
#import <stdlib.h>
#import <string.h>
#import <sys/resource.h>
#import <unistd.h>
#import "FabricTestMainThread.h"

/// XNU's darwin role of a process: `PRIO_DARWIN_ROLE` (6) and its value `PRIO_DARWIN_ROLE_UI_FOCAL` (1) in xnu's
/// bsd/sys/resource.h, the role RunningBoard gives the frontmost application. The public SDK leaves both out, so they are
/// private to the system; test support uses them, through `askForFrontmostApplicationRole` alone, and nothing in the app
/// may (FabricToolingTests' `DarwinRoleGuardTests`). Without the role the system caps the classes above default of a
/// process's threads (measured 2026-11-14: a spinning thread of the user-interactive class ran at scheduler priority 14
/// to 31, as a default one does; with the role, at 47 with a whole processor).
enum { FabricDarwinRole = 6, FabricDarwinRoleFocalUI = 1 };

/// What the constructor did with the main thread: 0 not yet, 1 raised, -1 left at the default on request, -2 refused.
static atomic_int raised = 0;
/// What the last request for the role returned: 0 granted, else the error number; -1 before any.
static atomic_int roleResult = -1;
/// Whether the role was asked for again once AppKit made the application.
static atomic_bool askedAfterAppKit = false;
/// AppKit's own `+[NSApplication sharedApplication]`.
static IMP originalSharedApplication = NULL;
/// How deep the calling thread is in `+[NSApplication sharedApplication]` (AppKit may call it while making the app).
static _Thread_local int sharedDepth = 0;

int fabric_test_main_thread_raised(void) {
    return atomic_load(&raised);
}

int fabric_test_process_role_result(void) {
    return atomic_load(&roleResult);
}

int fabric_test_process_role(void) {
    errno = 0;
    int role = getpriority(FabricDarwinRole, 0);
    return errno == 0 ? role : -1;
}

/// Whether the process logged that the system refused the role.
static atomic_bool refusalLogged = false;

/// Asks the system for the frontmost application's darwin role for this process: `setpriority` with xnu's private
/// `PRIO_DARWIN_ROLE` (see `FabricDarwinRole`). The only place Fabric names it, and test support only: nothing in the app
/// may ask for a role. When a later macOS refuses it, the process logs one line and the tests run as they did before,
/// at the default priority; nothing fails because of it.
static void askForFrontmostApplicationRole(void) {
    int result = setpriority(FabricDarwinRole, 0, FabricDarwinRoleFocalUI) == 0 ? 0 : errno;
    atomic_store(&roleResult, result);
    bool expected = false;
    if (result != 0 && atomic_compare_exchange_strong(&refusalLogged, &expected, true)) {
        dprintf(STDERR_FILENO, "test process: the system refused the frontmost application's role (errno %d); the tests run at the default priority\n", result);
    }
}

/// Gives the calling thread, the main thread, the user-initiated class: above the compilers sharing the Mac (23 to 31)
/// and below the owner's frontmost application's main thread (user-interactive, 47), which stays ahead of the tests.
static void raiseMainThread(void *unused) {
    (void)unused;
    atomic_store(&raised, pthread_set_qos_class_self_np(QOS_CLASS_USER_INITIATED, 0) == 0 ? 1 : -2);
}

/// `+[NSApplication sharedApplication]`: AppKit's own, which registers the process with the system as an application
/// that is not frontmost and so replaces its role (measured 2026-11-14: the role asked for before it was undone, the one
/// asked for after it held); then, when its outermost call returns for the first time, the role asked for again.
static id sharedApplication(id self, SEL _cmd) {
    sharedDepth += 1;
    id application = ((id (*)(id, SEL))originalSharedApplication)(self, _cmd);
    sharedDepth -= 1;
    bool expected = false;
    if (sharedDepth == 0 && atomic_compare_exchange_strong(&askedAfterAppKit, &expected, true)) {
        askForFrontmostApplicationRole();
    }
    return application;
}

/// Asks for the role and raises the main thread as the bundle loads: the main thread at once when the bundle loads on
/// it, else as the main queue's next block, which runs before any main-actor work the tests enqueue later; and, in a
/// process with AppKit, asks for the role again once AppKit made the application.
__attribute__((constructor)) static void installMainThreadClass(void) {
    const char *asked = getenv("FABRIC_TEST_MAIN_THREAD_QOS");
    if (asked != NULL && strcmp(asked, "default") == 0) {
        atomic_store(&raised, -1);
        return;
    }
    askForFrontmostApplicationRole();
    Class application = objc_getClass("NSApplication");
    Method shared = application != Nil ? class_getClassMethod(application, sel_registerName("sharedApplication")) : NULL;
    if (shared != NULL) {
        originalSharedApplication = method_setImplementation(shared, (IMP)sharedApplication);
    }
    if (pthread_main_np()) {
        raiseMainThread(NULL);
    } else {
        dispatch_async_f(dispatch_get_main_queue(), NULL, raiseMainThread);
    }
}
