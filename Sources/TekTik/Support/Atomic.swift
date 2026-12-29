import Foundation
import os

/// Olay musluğu iş parçacığı ile ana iş parçacığı arasında paylaşılan değerler için kilitli kutu.
final class Atomic<Value>: @unchecked Sendable {
    private var lock = os_unfair_lock_s()
    private var storage: Value

    init(_ value: Value) { storage = value }

    var value: Value {
        get {
            os_unfair_lock_lock(&lock)
            defer { os_unfair_lock_unlock(&lock) }
            return storage
        }
        set {
            os_unfair_lock_lock(&lock)
            storage = newValue
            os_unfair_lock_unlock(&lock)
        }
    }

    @discardableResult
    func mutate<R>(_ body: (inout Value) -> R) -> R {
        os_unfair_lock_lock(&lock)
        defer { os_unfair_lock_unlock(&lock) }
        return body(&storage)
    }
}
