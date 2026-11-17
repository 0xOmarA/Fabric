// The window guard (see FabricTestWindows.h). AppKit is reached through the Objective-C runtime alone, so a test
// process without AppKit loads nothing and installs nothing.
#import <Foundation/Foundation.h>
#import <dlfcn.h>
#import <math.h>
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
static IMP originalBeginSheet = NULL;
static IMP originalBeginCriticalSheet = NULL;
/// The windows the placement moved so far.
static atomic_long placedCount = 0;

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

/// The displays the guard and the placement judge by: each display's frame and visible frame in AppKit's global
/// coordinates, and the index of the one windows belong on.
typedef struct {
    __unsafe_unretained NSArray<NSValue *> *frames;
    __unsafe_unretained NSArray<NSValue *> *visibleFrames;
    NSUInteger target;
} Screens;

/// The stand-in displays a test set (`fabric_test_windows_stand_in`), or nil for the attached ones.
static NSArray<NSValue *> *standInFrames = nil;
static NSArray<NSValue *> *standInVisibleFrames = nil;
static NSUInteger standInTarget = 0;

/// The displays to judge by: the stand-ins a test set; else, when the run asks for the built-in display
/// (FABRIC_WINDOW_SCREEN=builtin) and another display is attached beside it, the attached ones with the built-in one as
/// the target. False when there is nothing to judge (no request, one display, no built-in display).
static BOOL screensNow(Screens *out, NSMutableArray<NSValue *> *frames, NSMutableArray<NSValue *> *visibleFrames) {
    if (standInFrames != nil) {
        out->frames = standInFrames;
        out->visibleFrames = standInVisibleFrames;
        out->target = standInTarget;
        return YES;
    }
    if (!targetScreenRequested()) {
        return NO;
    }
    NSArray *screens = send((id)objc_getClass("NSScreen"), "screens");
    if (screens.count < 2) {
        return NO;
    }
    NSUInteger target = NSNotFound;
    for (id screen in screens) {
        NSRect frame = ((NSRect (*)(id, SEL))objc_msgSend)(screen, sel("frame"));
        NSRect visible = ((NSRect (*)(id, SEL))objc_msgSend)(screen, sel("visibleFrame"));
        NSDictionary *description = send(screen, "deviceDescription");
        NSNumber *number = description[@"NSScreenNumber"];
        if (target == NSNotFound && number != nil && isBuiltin(number.unsignedIntValue)) {
            target = frames.count;
        }
        [frames addObject:[NSValue valueWithBytes:&frame objCType:@encode(NSRect)]];
        [visibleFrames addObject:[NSValue valueWithBytes:&visible objCType:@encode(NSRect)]];
    }
    if (target == NSNotFound) {
        return NO;
    }
    out->frames = frames;
    out->visibleFrames = visibleFrames;
    out->target = target;
    return YES;
}

static NSRect rectAt(NSArray<NSValue *> *rects, NSUInteger index) {
    NSRect rect;
    [rects[index] getValue:&rect size:sizeof rect];
    return rect;
}

/// One coordinate of a moved frame, as `WindowScreenPlacement.moved` carries it: the origin of a span of `length` within
/// the source, carried to the same fraction of the room a span of `size` has within the target, rounded and clamped.
static CGFloat carried(CGFloat origin, CGFloat length, CGFloat sourceMin, CGFloat sourceLength, CGFloat targetMin,
                       CGFloat targetLength, CGFloat size) {
    CGFloat room = sourceLength - length;
    CGFloat fraction = room > 0 ? fmin(fmax((origin - sourceMin) / room, 0), 1) : 0.5;
    CGFloat placed = round(targetMin + fraction * (targetLength - size));
    return fmin(fmax(placed, targetMin), targetMin + targetLength - size);
}

NSRect fabric_test_windows_placed(NSRect rect, NSArray<NSValue *> *screens, NSArray<NSValue *> *visibleFrames, NSUInteger target) {
    if (target >= screens.count || fabric_test_windows_touched(rect, screens, target) == nil) {
        return rect;
    }
    NSUInteger source = NSNotFound;
    CGFloat most = 0;
    for (NSUInteger index = 0; index < screens.count; index++) {
        NSRect common = NSIntersectionRect(rect, rectAt(screens, index));
        CGFloat area = common.size.width * common.size.height;
        if (area > most) {
            most = area;
            source = index;
        }
    }
    NSRect into = rectAt(visibleFrames, target);
    CGFloat width = fmin(rect.size.width, into.size.width);
    CGFloat height = fmin(rect.size.height, into.size.height);
    if (source == target) {
        // Mostly on the target, reaching onto another display: pulled inside by the least movement.
        CGFloat x = fmin(fmax(rect.origin.x, NSMinX(into)), NSMaxX(into) - width);
        CGFloat y = fmin(fmax(rect.origin.y, NSMinY(into)), NSMaxY(into) - height);
        return NSMakeRect(x, y, width, height);
    }
    NSRect from = rectAt(visibleFrames, source);
    return NSMakeRect(carried(rect.origin.x, rect.size.width, NSMinX(from), from.size.width, NSMinX(into), into.size.width, width),
                      carried(rect.origin.y, rect.size.height, NSMinY(from), from.size.height, NSMinY(into), into.size.height, height),
                      width, height);
}

void fabric_test_windows_stand_in(NSArray<NSValue *> *frames, NSArray<NSValue *> *visibleFrames, unsigned long target) {
    standInFrames = frames;
    standInVisibleFrames = visibleFrames;
    standInTarget = target;
}

long fabric_test_windows_placed_count(void) {
    return atomic_load(&placedCount);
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
static void checkWindowAgainst(id window, const char *how, const Screens *screens) {
    if (screens != NULL && reallyVisible(window)) {
        NSRect frame = ((NSRect (*)(id, SEL))objc_msgSend)(window, sel("frame"));
        NSString *others = fabric_test_windows_touched(frame, screens->frames, screens->target);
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
    Screens screens;
    NSMutableArray *frames = [NSMutableArray array], *visibleFrames = [NSMutableArray array];
    checkWindowAgainst(window, how, screensNow(&screens, frames, visibleFrames) ? &screens : NULL);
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
    Screens screens;
    NSMutableArray *frames = [NSMutableArray array], *visibleFrames = [NSMutableArray array];
    BOOL judged = NO, looked = NO;
    for (id window in send(*slot, "windows")) {
        if (!reallyVisible(window)) {
            continue;
        }
        if (!looked) {
            judged = screensNow(&screens, frames, visibleFrames);
            looked = YES;
        }
        checkWindowAgainst(window, "the sweep", judged ? &screens : NULL);
    }
    atomic_fetch_add(&checks, 1);
    atomic_fetch_add(&checkNanoseconds, now() - started);
}

/// Reports a menu about to pop up at `point` (screen coordinates) off the display the run asks for.
static void checkMenu(id menu, NSPoint point, const char *how) {
    long started = now();
    Screens screens;
    NSMutableArray *frames = [NSMutableArray array], *visibleFrames = [NSMutableArray array];
    if (screensNow(&screens, frames, visibleFrames)) {
        NSString *others = fabric_test_windows_touched(NSMakeRect(point.x, point.y, 1, 1), screens.frames, screens.target);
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

/// Whether `window` is in full screen, which the placement leaves where it is.
static BOOL inFullScreen(id window) {
    unsigned long style = ((unsigned long (*)(id, SEL))objc_msgSend)(window, sel("styleMask"));
    return (style & (1UL << 14)) != 0;
}

/// The frame `window` should take for `frame`: on the display the run asks for (`fabric_test_windows_placed`), or
/// `frame` itself when there is nothing to judge or it lies there already.
static NSRect placedFrame(id window, NSRect frame) {
    Screens screens;
    NSMutableArray *frames = [NSMutableArray array], *visibleFrames = [NSMutableArray array];
    if (inFullScreen(window) || !screensNow(&screens, frames, visibleFrames)) {
        return frame;
    }
    NSRect placed = fabric_test_windows_placed(frame, screens.frames, screens.visibleFrames, screens.target);
    if (!NSEqualRects(placed, frame)) {
        atomic_fetch_add(&placedCount, 1);
    }
    return placed;
}

/// Gives `window` its placed frame now, with AppKit's own call, when it lies elsewhere: before it is ordered in, and on
/// the host of a sheet as the sheet begins, so the sheet (an alert's too) opens from a frame on that display.
static void placeNow(id window) {
    NSRect frame = ((NSRect (*)(id, SEL))objc_msgSend)(window, sel("frame"));
    NSRect placed = placedFrame(window, frame);
    if (!NSEqualRects(placed, frame)) {
        ((void (*)(id, SEL, NSRect, BOOL))originalSetFrame)(window, sel("setFrame:display:"), placed, reallyVisible(window));
    }
}

void fabric_test_windows_place_for_showing(id window) {
    placeNow(window);
}

static void orderWindow(id self, SEL _cmd, long mode, long relative) {
    if (mode != 0) {
        placeNow(self);
    }
    ((void (*)(id, SEL, long, long))originalOrderWindow)(self, _cmd, mode, relative);
    if (mode != 0) {
        checkWindow(self, "orderWindow:relativeTo:");
    }
}

static void orderFrontRegardless(id self, SEL _cmd) {
    placeNow(self);
    ((void (*)(id, SEL))originalOrderFrontRegardless)(self, _cmd);
    checkWindow(self, "orderFrontRegardless");
}

static void setFrame(id self, SEL _cmd, NSRect frame, BOOL display) {
    if (reallyVisible(self)) {
        frame = placedFrame(self, frame);
    }
    ((void (*)(id, SEL, NSRect, BOOL))originalSetFrame)(self, _cmd, frame, display);
    checkWindow(self, "setFrame:display:");
}

static void setFrameAnimate(id self, SEL _cmd, NSRect frame, BOOL display, BOOL animate) {
    if (reallyVisible(self)) {
        frame = placedFrame(self, frame);
    }
    ((void (*)(id, SEL, NSRect, BOOL, BOOL))originalSetFrameAnimate)(self, _cmd, frame, display, animate);
    checkWindow(self, "setFrame:display:animate:");
}

/// A visible window's move to `frame` by origin: AppKit's own call when the frame stays on the display the run asks
/// for, else the placed frame in one step. True when it took the placed frame.
static BOOL movedPlaced(id window, NSRect frame) {
    if (!reallyVisible(window)) {
        return NO;
    }
    NSRect placed = placedFrame(window, frame);
    if (NSEqualRects(placed, frame)) {
        return NO;
    }
    ((void (*)(id, SEL, NSRect, BOOL))originalSetFrame)(window, sel("setFrame:display:"), placed, YES);
    return YES;
}

static void setFrameOrigin(id self, SEL _cmd, NSPoint origin) {
    NSRect frame = ((NSRect (*)(id, SEL))objc_msgSend)(self, sel("frame"));
    if (!movedPlaced(self, NSMakeRect(origin.x, origin.y, frame.size.width, frame.size.height))) {
        ((void (*)(id, SEL, NSPoint))originalSetFrameOrigin)(self, _cmd, origin);
    }
    checkWindow(self, "setFrameOrigin:");
}

static void setFrameTopLeft(id self, SEL _cmd, NSPoint point) {
    NSRect frame = ((NSRect (*)(id, SEL))objc_msgSend)(self, sel("frame"));
    if (!movedPlaced(self, NSMakeRect(point.x, point.y - frame.size.height, frame.size.width, frame.size.height))) {
        ((void (*)(id, SEL, NSPoint))originalSetFrameTopLeft)(self, _cmd, point);
    }
    checkWindow(self, "setFrameTopLeftPoint:");
}

/// `-[NSWindow beginSheet:completionHandler:]` and its critical form: the host is placed first, ordered in or not, so a
/// sheet begun on a host that never showed, which AppKit then shows as a window of its own beside the host's frame,
/// opens on the display the run asks for (SwiftUI's sheet windows and alerts run as sheets, 2026-11-16).
static void beginSheet(id self, SEL _cmd, id sheet, id handler) {
    placeNow(self);
    ((void (*)(id, SEL, id, id))originalBeginSheet)(self, _cmd, sheet, handler);
}

static void beginCriticalSheet(id self, SEL _cmd, id sheet, id handler) {
    placeNow(self);
    ((void (*)(id, SEL, id, id))originalBeginCriticalSheet)(self, _cmd, sheet, handler);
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
    fprintf(stderr, "window guard: %ld checks in %.3f ms, %ld reported, %ld placed\n", atomic_load(&checks),
            (double)atomic_load(&checkNanoseconds) / 1e6, atomic_load(&reported), atomic_load(&placedCount));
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
    originalBeginSheet = swapInstance(window, "beginSheet:completionHandler:", (IMP)beginSheet);
    originalBeginCriticalSheet = swapInstance(window, "beginCriticalSheet:completionHandler:", (IMP)beginCriticalSheet);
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
