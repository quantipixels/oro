/// Lets the main queue and run loop work until `done` holds or `timeout` passes, then for one
/// short turn more. It doesn't fail on a timeout: the assertions after it do. It suspends rather
/// than running `RunLoop.main`, which can't drain the main queue from inside one of its blocks.
@MainActor
func settle(_ timeout: Duration = .seconds(3), until done: () -> Bool = { true }) async throws {
    let end = ContinuousClock.now + timeout
    while !done(), ContinuousClock.now < end { try await Task.sleep(for: .milliseconds(10)) }
    try await Task.sleep(for: .milliseconds(50))
}
