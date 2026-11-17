import FabricAPI
import FabricCore
import FabricTestServer
import Testing

/// The in-memory server classifies its error answers by the app's own rule (`AnswerClassifier`, ES 1.3.4), so a test
/// against the stand-in sees what the app makes of the same answer. Each case is one where the server's former copy of
/// the rule differed from the app's; the expected value is the app's (FabricNet's `ClassifierTests` hold the same
/// rows), which the specification backs in each case.
struct ServerAnswerClassificationTests {
    /// One answer and what the app makes of it.
    struct Row: Sendable, CustomStringConvertible {
        /// What the row shows.
        let name: String
        /// The status.
        let status: Int
        /// The headers.
        let headers: [ResponseHeaders.Field]
        /// The body.
        let body: String
        /// The app's failure.
        let expected: NetworkFailure

        var description: String { name }
    }

    /// The rows.
    static let rows: [Row] = [
        // Only a 401 rejects the token (backbone 5.1): a 403 M_UNKNOWN_TOKEN is a refusal, never the session's end.
        Row(
            name: "403 M_UNKNOWN_TOKEN", status: 403, headers: [], body: #"{"errcode":"M_UNKNOWN_TOKEN","error":"x"}"#,
            expected: .rejected(.unknownToken(.hard), status: 403)),
        // M_LIMIT_EXCEEDED is a rate limit whatever the status, with its retry_after_ms.
        Row(
            name: "400 M_LIMIT_EXCEEDED", status: 400, headers: [], body: #"{"errcode":"M_LIMIT_EXCEEDED","retry_after_ms":2000}"#,
            expected: .rateLimited(retryAfter: .seconds(2))),
        // A 429 without a body takes its pause from Retry-After.
        Row(
            name: "429 Retry-After", status: 429, headers: [ResponseHeaders.Field(name: "Retry-After", value: "7")], body: "",
            expected: .rateLimited(retryAfter: .seconds(7))),
        // A proxy's 413 with no body is a body too large.
        Row(name: "413 without a body", status: 413, headers: [], body: "", expected: .rejected(.tooLarge, status: 413)),
        // M_UNKNOWN takes the meaning of its status: a 404 is not found.
        Row(name: "404 M_UNKNOWN", status: 404, headers: [], body: #"{"errcode":"M_UNKNOWN","error":"Not a known room"}"#,
            expected: .rejected(.notFound, status: 404)),
    ]

    /// Each answer is the app's failure at the stand-in.
    @Test(arguments: rows)
    func theStandInClassifiesAnAnswerAsTheAppDoes(_ row: Row) {
        // Arrange
        let headers = ResponseHeaders(fields: row.headers)

        // Act
        let failure = ServerAnswerClassification.failure(status: row.status, headers: headers, body: Array(row.body.utf8))

        // Assert
        #expect(failure == row.expected)
    }
}
