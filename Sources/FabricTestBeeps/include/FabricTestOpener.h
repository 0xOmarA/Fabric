// The opener guard of every test process (the lead, 2026-11-17: nothing a test runs may open the default browser, or
// any app, on this Mac): a test process never asks the system to open a link or a file. Part of FabricTestBeeps, the C
// test support linked into every test bundle, it installs itself as the bundle loads, in a process that has AppKit: it
// replaces NSWorkspace's calls that open a URL or a file in another app (`openURL:`, `openURL:configuration:
// completionHandler:`, `openURLs:withApplicationAtURL:configuration:completionHandler:`, the older `openFile:` family
// and `openURLs:withAppBundleIdentifier:...`) and that show a file in Finder (`activateFileViewerSelectingURLs:`,
// `selectFile:inFileViewerRootedAtPath:`) by versions that open nothing: each answers as the system does when it
// cannot open (NO, or its completion handler with an error) and reports the call to `fabric_test_system_open`, which
// FabricTestScratchTesting defines to fail the test whose call it was (`TestOpener`). Launching an application bundle
// (`openApplicationAtURL:configuration:completionHandler:`), which the GUI and platform suites do on purpose, is left
// to lint's L24, which allows it in those suites only.
#ifndef FABRIC_TEST_OPENER_H
#define FABRIC_TEST_OPENER_H

#include <stdbool.h>

#if defined(__OBJC__)
#import <Foundation/Foundation.h>
/// Hears each open the guard refused, described ("openURL: https://example.org/"). FabricTestScratchTesting defines
/// it; the guard's own weak definition, used when nothing else does, keeps the count in `fabric_test_opener_refused`.
void fabric_test_system_open(NSString *_Nonnull call);
#endif

/// Whether the guard replaced NSWorkspace's open calls in this process.
bool fabric_test_opener_watching(void);

/// How many opens the guard refused so far.
long fabric_test_opener_refused(void);

#endif
