import FabricAPI
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

@testable import FabricNet

/// The resume decisions of downloads (ES 1.3.8, Law 13) that need no wire: parsing `Content-Range`, choosing
/// the validator, and what an interrupted exchange leaves for the next call. The wire behaviour is checked
/// against the fault proxy's range serving in `DownloadResumeIntegrationTests`.
@Suite(.scratchDirectory) struct DownloadResumeTests {
    /// Only one satisfied byte range parses; an unsatisfied range, another unit and inverted or overlong bounds
    /// are refused, and a body continues the file only from its exact end to the representation's end.
    @Test func contentRangeParsesOnlySatisfiedByteRanges() {
        // Arrange
        let headers = ["bytes 600-999/1000", "bytes 600-999/*", "bytes */1000", "items 0-1/2", "bytes 5-4/10", "bytes 0-9/5"]

        // Act
        let parsed = headers.map(ContentRange.init(header:))

        // Assert
        #expect(parsed[0].map { [$0.first, $0.last] } == [600, 999])
        #expect(parsed[0]?.completeLength == .stated(1_000))
        #expect(parsed[1]?.completeLength == .unstated)
        #expect(parsed[2...].allSatisfy { $0 == nil })
        #expect(parsed[0]?.continuesToEnd(from: 600) == true)
        #expect(parsed[0]?.continuesToEnd(from: 500) == false)
    }

    /// A strong entity tag is preferred to a date; a weak tag alone offers nothing a range request could be
    /// conditional on.
    @Test func validatorPrefersStrongEntityTagAndRefusesWeakOne() {
        // Arrange
        let both = Self.headers(["ETag": "\"abc\"", "Last-Modified": "Wed, 21 Oct 2015 07:28:00 GMT"])
        let weakWithDate = Self.headers(["ETag": "W/\"abc\"", "Last-Modified": "Wed, 21 Oct 2015 07:28:00 GMT"])
        let weakOnly = Self.headers(["ETag": "W/\"abc\""])

        // Act
        let validators = [both, weakWithDate, weakOnly].map(DownloadValidator.init(headers:))

        // Assert
        #expect(validators == [.entityTag("\"abc\""), .lastModified("Wed, 21 Oct 2015 07:28:00 GMT"), nil])
    }

    /// Bytes of a whole-body answer that offered ranges and a validator are kept with a record, and the next
    /// call continues after them with `Range` and `If-Range`; bytes of an answer without `Accept-Ranges` are
    /// deleted, so the next call asks for the whole body.
    @Test func interruptedBodyIsKeptOnlyWhenTheAnswerOfferedRanges() throws {
        // Arrange
        let directory = try TestScratch.newFolder(named: "resume-unit")
        let offering = PartialDownload(destination: directory.appending(path: "a.bin"), resource: "/media/a")
        let silent = PartialDownload(destination: directory.appending(path: "b.bin"), resource: "/media/b")
        try Data(repeating: 7, count: 600).write(to: offering.file)
        try Data(repeating: 7, count: 600).write(to: silent.file)
        let offered = ResponseHead(status: 200, headers: Self.headers(["Accept-Ranges": "bytes", "ETag": "\"v1\""]))
        let notOffered = ResponseHead(status: 200, headers: Self.headers(["ETag": "\"v1\""]))

        // Act
        offering.settle(after: offered, start: .wholeBody, failure: .connectivity(.lostAfterSend))
        silent.settle(after: notOffered, start: .wholeBody, failure: .connectivity(.lostAfterSend))

        // Assert
        #expect(offering.resumePoint() == .continuing(offset: 600, validator: .entityTag("\"v1\"")))
        #expect(offering.resumePoint().headers.map(\.value) == ["identity", "bytes=600-", "\"v1\""])
        #expect(silent.resumePoint() == .wholeBody)
        #expect(!FileManager.default.fileExists(atPath: silent.file.path(percentEncoded: false)))
    }

    /// Bytes of a whole-body answer that offered ranges are kept whatever ended the exchange short of a refusal or a cut
    /// for size (`answerCutAsTooLargeIsNeverContinued`): a timeout after the request was sent (the coordinator's idle or
    /// first-byte deadline, a stall), a truncated body, a lost connection, a network change and a cancellation each leave
    /// them for the next call, so a slow link never restarts a large file from its first byte; an answer that was not
    /// 2xx wrote nothing worth continuing.
    @Test func bytesOfAnAnswerThatOfferedRangesSurviveEveryEndButARefusal() throws {
        // Arrange
        let directory = try TestScratch.newFolder(named: "resume-unit")
        let offered = ResponseHead(status: 200, headers: Self.headers(["Accept-Ranges": "bytes", "ETag": "\"v1\""]))
        let ends: [NetworkFailure] = [
            .outcomeUnknown(.timedOutAfterSend), .outcomeUnknown(.truncatedResponse), .outcomeUnknown(.connectionLostAfterSend),
            .connectivity(.lostAfterSend), .connectivity(.networkChanged), .cancelled,
        ]
        let partials = try ends.indices.map { index in
            let partial = PartialDownload(destination: directory.appending(path: "end-\(index).bin"), resource: "/media/end-\(index)")
            try Data(repeating: 3, count: 600).write(to: partial.file)
            return partial
        }
        let unavailable = PartialDownload(destination: directory.appending(path: "unavailable.bin"), resource: "/media/unavailable")
        try Data("busy".utf8).write(to: unavailable.file)

        // Act
        for (partial, end) in zip(partials, ends) {
            partial.settle(after: offered, start: .wholeBody, failure: end)
        }
        unavailable.settle(after: ResponseHead(status: 500, headers: Self.headers([:])), start: .wholeBody, failure: .serverUnavailable(status: 500))

        // Assert
        for (partial, end) in zip(partials, ends) {
            #expect(partial.resumePoint() == .continuing(offset: 600, validator: .entityTag("\"v1\"")), "after \(end)")
        }
        #expect(unavailable.resumePoint() == .wholeBody)
        #expect(!FileManager.default.fileExists(atPath: unavailable.file.path(percentEncoded: false)))
    }

    /// An answer cut for passing its bound (`ResponseBounds`) leaves nothing to continue, though it offered ranges: its
    /// bytes are longer than any file the server holds, so continuing them would only fetch more of the same.
    @Test func answerCutAsTooLargeIsNeverContinued() throws {
        // Arrange
        let directory = try TestScratch.newFolder(named: "resume-unit")
        let partial = PartialDownload(destination: directory.appending(path: "large.bin"), resource: "/media/large")
        try Data(repeating: 7, count: 600).write(to: partial.file)
        let offered = ResponseHead(status: 200, headers: Self.headers(["Accept-Ranges": "bytes", "ETag": "\"v1\""]))

        // Act
        partial.settle(after: offered, start: .wholeBody, failure: .protocolViolation(.tooLarge(limit: 500)))

        // Assert
        #expect(partial.resumePoint() == .wholeBody)
        #expect(!FileManager.default.fileExists(atPath: partial.file.path(percentEncoded: false)))
    }

    /// A record of another request is never continued, and a definitive refusal deletes the bytes and the
    /// record; a continuation that failed before any answer keeps both.
    @Test func recordOfAnotherResourceOrRefusalIsNeverContinued() throws {
        // Arrange
        let directory = try TestScratch.newFolder(named: "resume-unit")
        let destination = directory.appending(path: "c.bin")
        let original = PartialDownload(destination: destination, resource: "/media/c")
        try Data(repeating: 1, count: 100).write(to: original.file)
        let offered = ResponseHead(status: 200, headers: Self.headers(["Accept-Ranges": "bytes", "ETag": "\"v1\""]))
        original.settle(after: offered, start: .wholeBody, failure: .connectivity(.lostAfterSend))
        let other = PartialDownload(destination: destination, resource: "/media/other")
        let continuing = original.resumePoint()

        // Act
        let otherStart = other.resumePoint()
        original.settle(after: nil, start: continuing, failure: .connectivity(.refused))
        let afterRefusedConnection = original.resumePoint()
        original.settle(after: nil, start: continuing, failure: .rejected(.notFound, status: 404))

        // Assert
        #expect(otherStart == .wholeBody)
        #expect(afterRefusedConnection == continuing)
        #expect(original.resumePoint() == .wholeBody)
        #expect(!FileManager.default.fileExists(atPath: original.record.path(percentEncoded: false)))
    }

    /// Headers from a dictionary.
    private static func headers(_ values: [String: String]) -> ResponseHeaders {
        ResponseHeaders(fields: values.sorted { $0.key < $1.key }.map { ResponseHeaders.Field(name: $0.key, value: $0.value) })
    }
}
