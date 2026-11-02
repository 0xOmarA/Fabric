import Foundation
import Testing

/// BB-A28's readings of a running agent (`AppOnlyState`, CR-W12-88): a `heap` or `sample` report counts only when the
/// tool read the process, so a hardened agent the tool may not read fails the bundle variant instead of passing it with
/// no app-only object found. The reports here are the tools' output shapes, written out; no process is read.
@Suite struct AppOnlyStateTests {
    /// A readable agent's `heap` report yields exactly its rows whose class names an app-only fragment, Objective-C,
    /// Swift and `non-object` rows alike skipped unless they match.
    @Test func heapReportOfAReadableAgentNamesOnlyItsAppOnlyClasses() throws {
        // Arrange
        let report = ToolRun.Outcome(status: 0, standardOutput: Self.heapReport(rows: Self.objectRows + [Self.webRTCRow]), standardError: "")

        // Act
        let names = try AppOnlyState.objects(inHeapReport: report)

        // Assert
        #expect(names == ["RTCPeerConnection"])
    }

    /// A `heap` report of only `non-object` rows (what a process whose objects cannot be read leaves) fails as read
    /// nothing, where the old reading answered "no app-only object".
    @Test func heapReportWithoutAClassifiedObjectFails() {
        // Arrange
        let report = ToolRun.Outcome(status: 0, standardOutput: Self.heapReport(rows: []), standardError: "")

        // Act
        let reading = Result { () throws(AppOnlyStateError) in try AppOnlyState.objects(inHeapReport: report) }

        // Assert
        #expect(reading == .failure(.noneRead(tool: "heap")))
    }

    /// `heap`'s notice that the process is not debuggable (a hardened agent without `get-task-allow`) fails the
    /// reading even when the report still lists rows.
    @Test func heapNoticeThatTheAgentIsNotDebuggableFails() {
        // Arrange
        let notice = "Process 4242 is not debuggable. Due to security restrictions, heap can only show contents of readonly memory of restricted processes.\n"
        let report = ToolRun.Outcome(status: 0, standardOutput: Self.heapReport(rows: Self.objectRows), standardError: notice)

        // Act
        let reading = Result { () throws(AppOnlyStateError) in try AppOnlyState.objects(inHeapReport: report) }

        // Assert
        #expect(reading == .failure(.unreadable(tool: "heap")))
    }

    /// A tool that exits with a failure status fails the reading with that status, for `heap` and `sample` alike,
    /// whatever its standard output holds.
    @Test func toolThatExitsWithAFailureFailsTheReading() {
        // Arrange
        let heap = ToolRun.Outcome(status: 1, standardOutput: Self.heapReport(rows: Self.objectRows), standardError: "heap: cannot examine process 4242")
        let sample = ToolRun.Outcome(status: 1, standardOutput: Self.sampleReport(threads: Self.ordinaryThreads), standardError: "sample: cannot examine process 4242")

        // Act
        let heapReading = Result { () throws(AppOnlyStateError) in try AppOnlyState.objects(inHeapReport: heap) }
        let sampleReading = Result { () throws(AppOnlyStateError) in try AppOnlyState.threads(inSample: sample) }

        // Assert
        #expect(heapReading == .failure(.toolFailed(tool: "heap", status: 1, standardError: "heap: cannot examine process 4242")))
        #expect(sampleReading == .failure(.toolFailed(tool: "sample", status: 1, standardError: "sample: cannot examine process 4242")))
    }

    /// A readable agent's `sample` report yields exactly its thread lines that name app-only work.
    @Test func sampleReportOfAReadableAgentNamesOnlyItsAppOnlyThreads() throws {
        // Arrange
        let webRTC = "    1 Thread_7001003: webrtc_signaling_thread"
        let report = ToolRun.Outcome(status: 0, standardOutput: Self.sampleReport(threads: Self.ordinaryThreads + [webRTC]), standardError: "")

        // Act
        let lines = try AppOnlyState.threads(inSample: report)

        // Assert
        #expect(lines == [webRTC])
    }

    /// A `sample` report that lists no thread (every process has its main thread) fails as read nothing.
    @Test func sampleReportWithoutAThreadFails() {
        // Arrange
        let report = ToolRun.Outcome(status: 0, standardOutput: Self.sampleReport(threads: []), standardError: "")

        // Act
        let reading = Result { () throws(AppOnlyStateError) in try AppOnlyState.threads(inSample: report) }

        // Assert
        #expect(reading == .failure(.noneRead(tool: "sample")))
    }

    /// Object rows of an agent that holds no app-only object.
    private static let objectRows = [
        "    2030      64960      32.0   NSMutableArray                                    ObjC    CoreFoundation",
        "     120       3840      32.0   Swift._ContiguousArrayStorage<Swift.Int>          Swift   libswiftCore.dylib",
    ]

    /// The row of a WebRTC object.
    private static let webRTCRow = "       1        512     512.0   RTCPeerConnection                                 ObjC    WebRTC"

    /// The row of the unclassified allocations.
    private static let nonObjectRow = "   10154     943110      92.9   non-object"

    /// Ordinary thread lines of an agent.
    private static let ordinaryThreads = [
        "    825 Thread_7001001   DispatchQueue_1: com.apple.main-thread  (serial)", "    825 Thread_7001002: com.apple.NSEventThread",
    ]

    /// A `heap` report of one zone holding `rows`, with the non-object row first, as `heap` prints it.
    private static func heapReport(rows: [String]) -> String {
        (["Process:         Fabric [4242]", "", "Process 4242: 1 zone", "", "All zones: 12304 nodes malloced - 1011KB", "",
          "   COUNT      BYTES       AVG   CLASS_NAME                                        TYPE    BINARY",
          "   =====      =====       ===   ==========                                        ====    ======", nonObjectRow]
            + rows).joined(separator: "\n") + "\n"
    }

    /// A `sample` report whose call graph lists `threads`.
    private static func sampleReport(threads: [String]) -> String {
        (["Analysis of sampling Fabric (pid 4242) every 1 millisecond", "Process:         Fabric [4242]", "", "Call graph:"] + threads + ["", "Total number in stack (recursive counted multiple, when >=5):"])
            .joined(separator: "\n") + "\n"
    }
}
