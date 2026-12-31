import Foundation

/// One load shared by everyone who asks, kept until it is dropped or what it
/// was loaded from changes. A failed load is tried again next time.
/// Safe from any actor: the lock guards what is held.
public final class SharedLoad<Stamp: Equatable & Sendable, Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var held: (stamp: Stamp, task: Task<Value, Error>)?

    public init() {}

    public func value(for stamp: Stamp, load: @escaping @Sendable () async throws -> Value) async throws -> Value {
        let task = lock.withLock {
            if let held, held.stamp == stamp { return held.task }
            let task = Task.detached { try await load() }
            held = (stamp, task)
            return task
        }
        do {
            return try await task.value
        } catch {
            lock.withLock { if held?.task == task { held = nil } }
            throw error
        }
    }

    /// Lets the value go; whoever is already waiting for it still gets it.
    public func drop() { lock.withLock { held = nil } }
}
