/// A generic production type.
package struct Box<Value> {
    /// The value.
    package let value: Value

    /// A box of `value`.
    package init(_ value: Value) {
        self.value = value
    }
}

/// A production actor.
package actor Uploader {
    /// An uploader.
    package init() {}
}
