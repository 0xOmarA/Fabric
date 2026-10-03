/// Why a value did not decode into its typed view, and where (backbone 8.2).
///
/// The path runs from the outermost container inwards (`content.membership`), built as the error
/// propagates out of nested decoders; `Decoded.malformed` keeps it with the item's raw bytes.
package struct JSONDecodingError: Error, Sendable, Equatable {
    /// Keys and indices from the outermost container to the failing value.
    package let path: [JSONPathComponent]
    /// What was wrong.
    package let failure: JSONDecodingFailure

    /// An error at the value being decoded.
    package init(_ failure: JSONDecodingFailure) {
        path = []
        self.failure = failure
    }

    /// An error at a path.
    package init(path: [JSONPathComponent], failure: JSONDecodingFailure) {
        self.path = path
        self.failure = failure
    }

    /// The same error one level further out.
    package func prefixed(with component: JSONPathComponent) -> JSONDecodingError {
        JSONDecodingError(path: [component] + path, failure: failure)
    }
}

/// One step of a decoding path.
package enum JSONPathComponent: Sendable, Hashable {
    /// An object member.
    case key(JSONKey)
    /// An array element.
    case index(Int)
}

/// The reason a decoder refused a value.
package enum JSONDecodingFailure: Sendable, Equatable {
    /// A required key is absent.
    case missingKey(JSONKey)
    /// The value has another JSON type.
    case typeMismatch(expected: JSONKind, found: JSONKind)
    /// A number text outside the RFC 8259 grammar.
    case invalidNumber
    /// A number that does not fit the requested integer type (fractions and exponents included).
    case numberOutOfRange(String)
    /// Nesting deeper than `JSONValue.maximumDepth`.
    case depthLimitExceeded
    /// A higher-level rule failed; `JSONConstraintViolation.rule` names it.
    case constraint(JSONConstraintViolation)
    /// The value is a known envelope of a type the decoder does not model (`Decoded.unrecognized`).
    case unrecognized
}

/// A violated rule of a higher layer, such as an identifier grammar.
///
/// FabricJSON sits below every protocol type, so it cannot name their error enums; the decoder that
/// owns a rule reports it under a stable dotted name (`identifier.userId.tooLong`) that tests and logs
/// can match without parsing text.
package struct JSONConstraintViolation: Sendable, Hashable {
    /// The stable dotted name of the rule.
    package let rule: String

    /// A violation of `rule`.
    package init(rule: String) {
        self.rule = rule
    }
}
