// The window guard (see FabricTestWindows.h). AppKit is reached through the Objective-C runtime alone, so a test
// process without AppKit loads nothing and installs nothing.
#import <Foundation/Foundation.h>
#import <dlfcn.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import <stdatomic.h>
#import <stdio.h>
#import <stdlib.h>
#import <string.h>
#import <time.h>
#import "FabricTestWindows.h"

/// Whether the hooks are in place.
static atomic_bool watching = false;
/// The checks made and the nanoseconds they took, for the guard's cost.
static atomic_long checks = 0;
static atomic_long checkNanoseconds = 0;
/// The windows reported so far.
static atomic_long reported = 0;

/// AppKit's own implementations the hooks call first.
static IMP originalOrderWindow = NULL;
static IMP originalOrderFrontRegardless = NULL;
static IMP originalSetFrame = NULL;
static IMP originalSetFrameAnimate = NULL;
static IMP originalSetFrameOrigin = NULL;
static IMP originalSetFrameTopLeft = NULL;
static IMP originalPopUp = NULL;
static IMP originalPopUpContext = NULL;

/// The default listener: the window stays counted, and FabricTestScratchTesting's strong definition replaces this one.
__attribute__((weak)) void fabric_test_window_off_screen(NSString *window) {
    (void)window;
}

static SEL sel(const char *name) { return sel_registerName(name); }

/// CGDisplayIsBuiltin, looked up at run time so the target links no framework of its own.
static uint32_t isBuiltin(uint32_t display) {
    static uint32_t (*function)(uint32_t) = NULL;
    if (function == NULL) {
        function = (uint32_t (*)(uint32_t))dlsym(RTLD_DEFAULT, "CGDisplayIsBuiltin");
    }
    return function != NULL ? function(display) : 0;
}
static id send(id target, const char *name) { return ((id (*)(id, SEL))objc_msgSend)(target, sel(name)); }

/// Whether the run asks for the built-in display (FABRIC_WINDOW_SCREEN=builtin).
static bool targetScreenRequested(void) {
    const char *requested = getenv("FABRIC_WINDOW_SCREEN");
    return requested != NULL && strcasecmp(requested, "builtin") == 0;
}

/// The built-in screen when the run asks for it (FABRIC_WINDOW_SCREEN=builtin) and another screen is attached, else nil.
static id targetScreen(void) {
    if (!targetScreenRequested()) {
        return nil;
    }
    NSArray *screens = send((id)objc_getClass("NSScreen"), "screens");
    if (screens.count < 2) {
        return nil;
    }
    for (id screen in screens) {
        NSDictionary *description = send(screen, "deviceDescription");
        NSNumber *number = description[@"NSScreenNumber"];
        if (number != nil && isBuiltin(number.unsignedIntValue)) {
            return screen;
        }
    }
    return nil;
}

NSString *fabric_test_windows_touched(NSRect rect, NSArray<NSValue *> *screens, NSUInteger target) {
    NSMutableArray *touched = [NSMutableArray array];
    [screens enumerateObjectsUsingBlock:^(NSValue *value, NSUInteger index, BOOL *stop) {
        (void)stop;
        NSRect frame;
        [value getValue:&frame size:sizeof frame];
        if (index != target && NSIntersectsRect(rect, frame)) {
            [touched addObject:NSStringFromRect(frame)];
        }
    }];
    return touched.count ? [touched componentsJoinedByString:@", "] : nil;
}

/// The screens other than `target` that `rect` (AppKit's global coordinates) touches, as text, or nil.
static NSString *otherScreens(NSRect rect, id target) {
    NSMutableArray<NSValue *> *frames = [NSMutableArray array];
    NSUInteger targetIndex = NSNotFound;
    for (id screen in send((id)objc_getClass("NSScreen"), "screens")) {
        NSRect frame = ((NSRect (*)(id, SEL))objc_msgSend)(screen, sel("frame"));
        if (screen == target) {
            targetIndex = frames.count;
        }
        [frames addObject:[NSValue valueWithBytes:&frame objCType:@encode(NSRect)]];
    }
    return fabric_test_windows_touched(rect, frames, targetIndex);
}

static long now(void) {
    struct timespec spec;
    clock_gettime(CLOCK_UPTIME_RAW, &spec);
    return (long)spec.tv_sec * 1000000000L + spec.tv_nsec;
}

/// The windows reported, by number, with the frame they were reported at: a window is reported once per place.
static NSMutableDictionary<NSNumber *, NSString *> *reportedAt = nil;

/// Whether `window` is ordered in, as AppKit itself answers: a test's stand-in that overrides `isVisible` to say it
/// shows without ever reaching the window server is not.
static BOOL reallyVisible(id window) {
    static BOOL (*appKit)(id, SEL) = NULL;
    if (appKit == NULL) {
        appKit = (BOOL (*)(id, SEL))class_getMethodImplementation(objc_getClass("NSWindow"), sel("isVisible"));
    }
    return appKit(window, sel("isVisible"));
}

static const char *nameOf(id object) {
    return class_getName(((Class (*)(id, SEL))objc_msgSend)(object, sel("class")));
}

/// Reports `window` when it is visible and its frame touches a screen other than the one the run asks for, once for
/// each place it lies at.
static void checkWindowAgainst(id window, const char *how, id target) {
    if (target != nil && reallyVisible(window)) {
        NSRect frame = ((NSRect (*)(id, SEL))objc_msgSend)(window, sel("frame"));
        NSString *others = otherScreens(frame, target);
        NSNumber *number = @(((long (*)(id, SEL))objc_msgSend)(window, sel("windowNumber")));
        NSString *place = NSStringFromRect(frame);
        if (others != nil && ![reportedAt[number] isEqualToString:place]) {
            if (reportedAt == nil) {
                reportedAt = [NSMutableDictionary dictionary];
            }
            reportedAt[number] = place;
            long level = ((long (*)(id, SEL))objc_msgSend)(window, sel("level"));
            NSString *title = send(window, "title");
            id parent = send(window, "parentWindow");
            NSString *parentText = @"";
            if (parent != nil) {
                NSRect parentFrame = ((NSRect (*)(id, SEL))objc_msgSend)(parent, sel("frame"));
                NSString *parentTitle = send(parent, "title");
                parentText = [NSString stringWithFormat:@", child of %s%@ at %@", nameOf(parent),
                    parentTitle.length ? [NSString stringWithFormat:@" \"%@\"", parentTitle] : @"", NSStringFromRect(parentFrame)];
            }
            atomic_fetch_add(&reported, 1);
            fabric_test_window_off_screen([NSString stringWithFormat:
                @"a window of the test process lies off the built-in display FABRIC_WINDOW_SCREEN names: %s, level %ld, "
                @"frame %@%@%@, after %s; it touches %@. Place it (or its parent) on that display "
                @"(WindowScreenPlacement.process) before it shows, or keep it off screen",
                nameOf(window), level, place, title.length ? [NSString stringWithFormat:@", title \"%@\"", title] : @"",
                parentText, how, others]);
        }
    }
}

/// Checks one window against the display the run asks for, counting the check and its time.
static void checkWindow(id window, const char *how) {
    long started = now();
    checkWindowAgainst(window, how, targetScreen());
    atomic_fetch_add(&checks, 1);
    atomic_fetch_add(&checkNanoseconds, now() - started);
}

/// The sweep: every window of the process, whatever ordered or moved it (AppKit itself, the text input system, a move
/// no hook sees), checked once a second on the main run loop in its common modes. The hooks catch a window as it shows;
/// the sweep is the backstop for what reaches the screen without them.
static void sweep(CFRunLoopTimerRef timer, void *info) {
    (void)timer;
    (void)info;
    // AppKit's NSApp, read without making one (a test process that never made an application has no window either),
    // looked up once.
    static __unsafe_unretained id *slot = NULL;
    if (slot == NULL) {
        slot = (__unsafe_unretained id *)dlsym(RTLD_DEFAULT, "NSApp");
    }
    if (slot == NULL || *slot == nil) {
        return;
    }
    long started = now();
    id target = nil;
    BOOL looked = NO;
    for (id window in send(*slot, "windows")) {
        if (!reallyVisible(window)) {
            continue;
        }
        if (!looked) {
            target = targetScreen();
            looked = YES;
        }
        checkWindowAgainst(window, "the sweep", target);
    }
    atomic_fetch_add(&checks, 1);
    atomic_fetch_add(&checkNanoseconds, now() - started);
}

/// Reports a menu about to pop up at `point` (screen coordinates) off the display the run asks for.
static void checkMenu(id menu, NSPoint point, const char *how) {
    long started = now();
    id target = targetScreen();
    if (target != nil) {
        NSString *others = otherScreens(NSMakeRect(point.x, point.y, 1, 1), target);
        if (others != nil) {
            NSString *title = send(menu, "title");
            atomic_fetch_add(&reported, 1);
            fabric_test_window_off_screen([NSString stringWithFormat:
                @"a menu of the test process pops up off the built-in display FABRIC_WINDOW_SCREEN names: %s \"%@\" at "
                @"%@, by %s; it touches %@. Its view's window lies there: place that window on the built-in display, and "
                @"remember that a menu a test pops up tracks on the main thread until someone dismisses it",
                class_getName(((Class (*)(id, SEL))objc_msgSend)(menu, sel("class"))), title ?: @"", NSStringFromPoint(point), how,
                others]);
        }
    }
    atomic_fetch_add(&checks, 1);
    atomic_fetch_add(&checkNanoseconds, now() - started);
}

static void orderWindow(id self, SEL _cmd, long mode, long relative) {
    ((void (*)(id, SEL, long, long))originalOrderWindow)(self, _cmd, mode, relative);
    if (mode != 0) {
        checkWindow(self, "orderWindow:relativeTo:");
    }
}

static void orderFrontRegardless(id self, SEL _cmd) {
    ((void (*)(id, SEL))originalOrderFrontRegardless)(self, _cmd);
    checkWindow(self, "orderFrontRegardless");
}

static void setFrame(id self, SEL _cmd, NSRect frame, BOOL display) {
    ((void (*)(id, SEL, NSRect, BOOL))originalSetFrame)(self, _cmd, frame, display);
    checkWindow(self, "setFrame:display:");
}

static void setFrameAnimate(id self, SEL _cmd, NSRect frame, BOOL display, BOOL animate) {
    ((void (*)(id, SEL, NSRect, BOOL, BOOL))originalSetFrameAnimate)(self, _cmd, frame, display, animate);
    checkWindow(self, "setFrame:display:animate:");
}

static void setFrameOrigin(id self, SEL _cmd, NSPoint origin) {
    ((void (*)(id, SEL, NSPoint))originalSetFrameOrigin)(self, _cmd, origin);
    checkWindow(self, "setFrameOrigin:");
}

static void setFrameTopLeft(id self, SEL _cmd, NSPoint point) {
    ((void (*)(id, SEL, NSPoint))originalSetFrameTopLeft)(self, _cmd, point);
    checkWindow(self, "setFrameTopLeftPoint:");
}

/// `-[NSMenu popUpMenuPositioningItem:atLocation:inView:]`: the location is in the view's coordinates, or the screen's
/// when there is no view.
static BOOL popUp(id self, SEL _cmd, id item, NSPoint location, id view) {
    NSPoint point = location;
    id window = view != nil ? send(view, "window") : nil;
    if (window != nil) {
        NSPoint inWindow = ((NSPoint (*)(id, SEL, NSPoint, id))objc_msgSend)(view, sel("convertPoint:toView:"), location, nil);
        point = ((NSPoint (*)(id, SEL, NSPoint))objc_msgSend)(window, sel("convertPointToScreen:"), inWindow);
    }
    checkMenu(self, point, "popUpMenuPositioningItem:atLocation:inView:");
    return ((BOOL (*)(id, SEL, id, NSPoint, id))originalPopUp)(self, _cmd, item, location, view);
}

/// `+[NSMenu popUpContextMenu:withEvent:forView:]`: the event's location in its window.
static void popUpContext(id self, SEL _cmd, id menu, id event, id view) {
    NSPoint point = ((NSPoint (*)(id, SEL))objc_msgSend)(event, sel("locationInWindow"));
    id window = send(event, "window") ?: (view != nil ? send(view, "window") : nil);
    if (window != nil) {
        point = ((NSPoint (*)(id, SEL, NSPoint))objc_msgSend)(window, sel("convertPointToScreen:"), point);
    }
    checkMenu(menu, point, "popUpContextMenu:withEvent:forView:");
    ((void (*)(id, SEL, id, id, id))originalPopUpContext)(self, _cmd, menu, event, view);
}

static IMP swapInstance(Class owner, const char *name, IMP hook) {
    Method method = class_getInstanceMethod(owner, sel(name));
    return method ? method_setImplementation(method, hook) : NULL;
}

/// With FABRIC_WINDOW_GUARD_STATS set, the guard's cost as the process exits: the checks it made and their time.
static void writeStats(void) {
    fprintf(stderr, "window guard: %ld checks in %.3f ms, %ld reported\n", atomic_load(&checks),
            (double)atomic_load(&checkNanoseconds) / 1e6, atomic_load(&reported));
}

/// Installs the guard once, as the test bundle loads, after AppKit (a dependency) has loaded.
__attribute__((constructor)) static void install(void) {
    Class window = objc_getClass("NSWindow");
    Class menu = objc_getClass("NSMenu");
    if (window == Nil || menu == Nil || objc_getClass("NSScreen") == Nil || atomic_load(&watching)) {
        return;
    }
    originalOrderWindow = swapInstance(window, "orderWindow:relativeTo:", (IMP)orderWindow);
    originalOrderFrontRegardless = swapInstance(window, "orderFrontRegardless", (IMP)orderFrontRegardless);
    originalSetFrame = swapInstance(window, "setFrame:display:", (IMP)setFrame);
    originalSetFrameAnimate = swapInstance(window, "setFrame:display:animate:", (IMP)setFrameAnimate);
    originalSetFrameOrigin = swapInstance(window, "setFrameOrigin:", (IMP)setFrameOrigin);
    originalSetFrameTopLeft = swapInstance(window, "setFrameTopLeftPoint:", (IMP)setFrameTopLeft);
    originalPopUp = swapInstance(menu, "popUpMenuPositioningItem:atLocation:inView:", (IMP)popUp);
    Method context = class_getClassMethod(menu, sel("popUpContextMenu:withEvent:forView:"));
    originalPopUpContext = context ? method_setImplementation(context, (IMP)popUpContext) : NULL;
    atomic_store(&watching, originalOrderWindow != NULL && originalPopUp != NULL);
    if (targetScreenRequested()) {
        CFRunLoopTimerRef timer = CFRunLoopTimerCreate(NULL, CFAbsoluteTimeGetCurrent() + 1, 1, 0, 0, sweep, NULL);
        CFRunLoopAddTimer(CFRunLoopGetMain(), timer, kCFRunLoopCommonModes);
        CFRelease(timer);
    }
    if (getenv("FABRIC_WINDOW_GUARD_STATS") != NULL) {
        atexit(writeStats);
    }
}

bool fabric_test_windows_watching(void) {
    return atomic_load(&watching);
}

long fabric_test_windows_checks(void) {
    return atomic_load(&checks);
}

long fabric_test_windows_check_nanoseconds(void) {
    return atomic_load(&checkNanoseconds);
}

long fabric_test_windows_reported(void) {
    return atomic_load(&reported);
}
