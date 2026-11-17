// The opener guard (see FabricTestOpener.h). AppKit is reached through the Objective-C runtime alone, so a test
// process without AppKit loads nothing and installs nothing.

#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import <stdatomic.h>

#import "FabricTestOpener.h"

/// Whether the hooks are in place.
static atomic_bool watching = false;
/// The opens refused so far.
static atomic_long refused = 0;

/// The default listener: the open stays counted, and FabricTestScratchTesting's strong definition replaces this one.
__attribute__((weak)) void fabric_test_system_open(NSString *call) {
    (void)call;
}

bool fabric_test_opener_watching(void) { return atomic_load(&watching); }
long fabric_test_opener_refused(void) { return atomic_load(&refused); }

/// Counts and reports one refused call.
static void refuse(NSString *call) {
    atomic_fetch_add(&refused, 1);
    fabric_test_system_open(call);
}

/// The error a refused call's completion handler receives.
static NSError *refusal(void) {
    return [NSError errorWithDomain:NSCocoaErrorDomain
                               code:NSFeatureUnsupportedError
                           userInfo:@{NSLocalizedDescriptionKey: @"A test process opens nothing (FabricTestOpener.h)."}];
}

static NSString *described(id urls) {
    if ([urls isKindOfClass:[NSArray class]]) {
        NSMutableArray *parts = [NSMutableArray array];
        for (id url in (NSArray *)urls) {
            [parts addObject:[url description] ?: @"?"];
        }
        return [parts componentsJoinedByString:@", "];
    }
    return [urls description] ?: @"nil";
}

static BOOL openURL(id self, SEL _cmd, id url) {
    refuse([NSString stringWithFormat:@"openURL: %@", described(url)]);
    return NO;
}

static void openURLConfiguration(id self, SEL _cmd, id url, id configuration, void (^handler)(id, NSError *)) {
    refuse([NSString stringWithFormat:@"openURL:configuration:completionHandler: %@", described(url)]);
    if (handler != nil) {
        handler(nil, refusal());
    }
}

static void openURLsWithApplication(id self, SEL _cmd, id urls, id application, id configuration, void (^handler)(id, NSError *)) {
    refuse([NSString stringWithFormat:@"openURLs:withApplicationAtURL: %@ in %@", described(urls), described(application)]);
    if (handler != nil) {
        handler(nil, refusal());
    }
}

static BOOL openURLsWithBundle(id self, SEL _cmd, id urls, id bundle, unsigned long options, id descriptor, void *identifiers) {
    refuse([NSString stringWithFormat:@"openURLs:withAppBundleIdentifier: %@ in %@", described(urls), described(bundle)]);
    return NO;
}

static BOOL openFile(id self, SEL _cmd, id path) {
    refuse([NSString stringWithFormat:@"openFile: %@", described(path)]);
    return NO;
}

static BOOL openFileWithApplication(id self, SEL _cmd, id path, id application) {
    refuse([NSString stringWithFormat:@"openFile:withApplication: %@ in %@", described(path), described(application)]);
    return NO;
}

static BOOL openFileWithApplicationDeactivate(id self, SEL _cmd, id path, id application, BOOL deactivate) {
    refuse([NSString stringWithFormat:@"openFile:withApplication:andDeactivate: %@ in %@", described(path), described(application)]);
    return NO;
}

static void activateFileViewer(id self, SEL _cmd, id urls) {
    refuse([NSString stringWithFormat:@"activateFileViewerSelectingURLs: %@", described(urls)]);
}

static BOOL selectFile(id self, SEL _cmd, id path, id root) {
    refuse([NSString stringWithFormat:@"selectFile:inFileViewerRootedAtPath: %@", described(path)]);
    return NO;
}

/// Replaces `name` of `owner` by `hook`; whether it was there.
static bool replace(Class owner, const char *name, IMP hook) {
    Method method = class_getInstanceMethod(owner, sel_registerName(name));
    if (method == NULL) {
        return false;
    }
    method_setImplementation(method, hook);
    return true;
}

/// Installs the guard once, as the test bundle loads, after AppKit (a dependency) has loaded.
__attribute__((constructor)) static void installOpenerGuard(void) {
    Class workspace = objc_getClass("NSWorkspace");
    if (workspace == Nil || atomic_load(&watching)) {
        return;
    }
    bool url = replace(workspace, "openURL:", (IMP)openURL);
    bool configured = replace(workspace, "openURL:configuration:completionHandler:", (IMP)openURLConfiguration);
    bool application = replace(workspace, "openURLs:withApplicationAtURL:configuration:completionHandler:", (IMP)openURLsWithApplication);
    replace(workspace, "openURLs:withAppBundleIdentifier:options:additionalEventParamDescriptor:launchIdentifiers:", (IMP)openURLsWithBundle);
    replace(workspace, "openFile:", (IMP)openFile);
    replace(workspace, "openFile:withApplication:", (IMP)openFileWithApplication);
    replace(workspace, "openFile:withApplication:andDeactivate:", (IMP)openFileWithApplicationDeactivate);
    replace(workspace, "activateFileViewerSelectingURLs:", (IMP)activateFileViewer);
    replace(workspace, "selectFile:inFileViewerRootedAtPath:", (IMP)selectFile);
    atomic_store(&watching, url && configured && application);
}
