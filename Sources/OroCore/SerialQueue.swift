/// Runs jobs one at a time, in the order they were added.
@MainActor
public final class SerialQueue {
    private var last: Task<Void, Never>?

    public nonisolated init() {}

    public func add(_ job: @escaping @Sendable () async -> Void) {
        let before = last
        last = Task.detached(priority: .userInitiated) {
            await before?.value
            await job()
        }
    }
}
