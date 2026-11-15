import FabricAPI
import FabricCore
import FabricJSON
@testable import FabricNet
import Testing

/// The homeserver's clock read from an answer's `Date` (backbone 3.7, EI 1.10), also when an intermediary in front of
/// the server stamped its own before the server's: URLSession hands the two field lines over as one value joined by a
/// comma (RFC 9110 section 5.3), and the refresh schedule of every token depends on reading it.
struct ServerDateTests {
    /// 06 Nov 1994 08:49:37 GMT.
    static let first = ServerInstant(milliseconds: 784_111_777_000)
    /// One second later.
    static let second = ServerInstant(milliseconds: 784_111_778_000)

    /// One date reads as it always did; two or three joined dates of any of the three formats read as the newest of
    /// them, in either order; a list keeps the dates it holds when one of its parts is no date; an empty value and a
    /// value with no date read as no date.
    @Test func dateFieldReadsOneDateOrTheNewestOfSeveral() {
        // Arrange
        let values = [
            "Sun, 06 Nov 1994 08:49:37 GMT",
            "Sun, 06 Nov 1994 08:49:37 GMT, Sun, 06 Nov 1994 08:49:38 GMT",
            "Sun, 06 Nov 1994 08:49:38 GMT,Sun, 06 Nov 1994 08:49:37 GMT",
            "Sunday, 06-Nov-94 08:49:37 GMT, Sun Nov  6 08:49:38 1994, Sun, 06 Nov 1994 08:49:37 GMT",
            "Sun, 06 Nov 1994 08:49:37 GMT, yesterday",
            "",
            "yesterday, today",
        ]

        // Act
        let read = values.map { HTTPDate.serverDate(in: ResponseHeaders(fields: [ResponseHeaders.Field(name: "Date", value: $0)])) }

        // Assert
        #expect(read == [Self.first, Self.second, Self.second, Self.second, Self.first, nil, nil])
    }

    /// An answer whose `Date` came twice, as URLSession hands it over, dates the answer; before, it read as an answer
    /// the server did not date, so no token it issued got a refresh schedule.
    @Test func answerWithARepeatedDateIsDated() {
        // Arrange
        let response = TransportResponse(
            status: 200,
            headers: ResponseHeaders(fields: [
                ResponseHeaders.Field(name: "Date", value: "Sun, 06 Nov 1994 08:49:37 GMT, Sun, 06 Nov 1994 08:49:38 GMT")
            ]),
            body: .memory(Array("{}".utf8)))

        // Act
        let date = RequestCoordinator.serverDate(of: response)

        // Assert
        #expect(date == .known(Self.second))
    }
}
