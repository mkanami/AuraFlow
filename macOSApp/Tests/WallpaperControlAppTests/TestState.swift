import Foundation

/// Test-owned state that callbacks under test read. Production APIs take
/// those callbacks as `@Sendable`, so a test cannot keep mutating a captured
/// local variable; it changes this value instead.
final class TestState<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: Value

    init(_ value: Value) { storage = value }

    var value: Value {
        get { lock.withLock { storage } }
        set { lock.withLock { storage = newValue } }
    }
}
