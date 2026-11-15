import AppKit
import Darwin
import FabricTestScratchTesting
import Foundation
import Testing

/// Every test process's main thread runs at the user-initiated class in a process with the frontmost application's
/// role, so an interface suite's main thread keeps its priority above the compilers that share the Mac and below the
/// owner's frontmost app (FabricTestBeeps' `FabricTestMainThread.h`).
struct MainThreadClassTests {
    /// A main-actor test runs on a main thread of the user-initiated class, raised as the bundle loaded, in a process
    /// that keeps the frontmost application's role once AppKit has made the application (which replaces the role); a
    /// system that refuses the role leaves the tests at the default priority, logged, and fails nothing; a run that
    /// asked for the default class (`FABRIC_TEST_MAIN_THREAD_QOS=default`, for a measurement) runs at the default.
    @MainActor @Test func theMainThreadRunsAtTheUserInitiatedClassInAnApplicationRole() {
        // Arrange
        let askedForDefault = ProcessInfo.processInfo.environment["FABRIC_TEST_MAIN_THREAD_QOS"] == "default"

        // Act
        _ = NSApplication.shared
        let onMain = Thread.isMainThread
        let current = qos_class_self()
        let role = MainThreadClass.role

        // Assert
        #expect(onMain)
        if askedForDefault {
            #expect(MainThreadClass.leftAtDefault)
        } else {
            #expect(MainThreadClass.raised)
            #expect(current == QOS_CLASS_USER_INITIATED, "\(current.rawValue)")
            if !MainThreadClass.roleRefused {
                #expect(MainThreadClass.hasApplicationRole)
                #expect(role == 1, "the process's role after AppKit made the application: \(role)")
            }
        }
    }
}
