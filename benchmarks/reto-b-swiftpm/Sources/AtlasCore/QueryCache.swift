import Foundation

/// Async cache with TTL used by expensive mission scoring.
///
/// TODO(RETO): implement real expiry and same-key concurrency coalescing.
public actor QueryCache<Key: Hashable & Sendable, Value: Sendable> {
    private struct Entry {
        let value: Value
        let expiresAt: Date
    }

    private let ttl: TimeInterval
    private var storage: [Key: Entry] = [:]

    public init(ttl: TimeInterval) {
        self.ttl = ttl
    }

    public func value(for key: Key, loader: @Sendable () async throws -> Value) async throws -> Value {
        // BUG RETO #4: expired entries are treated as valid forever.
        if let cached = storage[key] {
            return cached.value
        }

        // BUG RETO #5: every concurrent caller starts its own loader for the same key.
        let loaded = try await loader()
        storage[key] = Entry(value: loaded, expiresAt: Date().addingTimeInterval(ttl))
        return loaded
    }

    public func invalidate(_ key: Key) {
        storage.removeValue(forKey: key)
    }

    public func removeAll() {
        storage.removeAll()
    }
}
