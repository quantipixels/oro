import XCTest
@testable import Oro

final class UpdaterTests: XCTestCase {
    override func tearDown() {
        Stub.reset()
        super.tearDown()
    }

    func testRunProcessDrainsLargeStdoutAndStderrWithoutDeadlock() throws {
        let script = "python3 -c 'import sys; sys.stdout.write(\"o\"*100000); sys.stderr.write(\"e\"*100000)'"
        let out = try Updater.runProcess("/bin/sh", ["-c", script], timeout: 10)
        XCTAssertEqual(out.count, 100_000)
    }

    func testRunProcessTimesOutOnHangingCommand() {
        XCTAssertThrowsError(try Updater.runProcess("/bin/sleep", ["10"], timeout: 0.2)) { error in
            XCTAssertTrue(error.localizedDescription.contains("Timed out"))
        }
    }

    // MARK: Checking

    @MainActor
    func testNewerVersionIsOfferedAndItsNotesAreNotFetchedAgain() async {
        Stub.answer(Self.release("v1.3.0"))
        let updater = makeUpdater()
        let found = await check(updater)
        XCTAssertEqual(found, "1.3.0")
        XCTAssertEqual(updater.available, "1.3.0")
        XCTAssertEqual(updater.status, "Oro 1.3.0 is available.")
        XCTAssertFalse(updater.busy)

        let notes = await notes(updater, "1.3.0")
        XCTAssertEqual(notes, "- Faster")
        XCTAssertEqual(Stub.requests.map(\.url), [Config.Update.latestReleaseURL])
        XCTAssertEqual(Stub.requests.first?.value(forHTTPHeaderField: "User-Agent"), "Oro/1.2.0")
        XCTAssertEqual(Stub.requests.first?.value(forHTTPHeaderField: "X-GitHub-Api-Version"), "2022-11-28")
    }

    @MainActor
    func testNotesForAnotherVersionComeFromItsTag() async {
        Stub.answer(Self.release("v1.1.0"))
        let notes = await notes(makeUpdater(), "1.1.0")
        XCTAssertEqual(notes, "- Faster")
        XCTAssertEqual(Stub.requests.map(\.url), [Config.Update.releaseTagURL(version: "1.1.0")])
    }

    @MainActor
    func testSameOrOlderVersionIsUpToDate() async {
        for tag in ["v1.2.0", "v1.1.9"] {
            Stub.answer(Self.release(tag))
            let updater = makeUpdater()
            let found = await check(updater)
            XCTAssertNil(found)
            XCTAssertNil(updater.available)
            XCTAssertEqual(updater.status, "Oro 1.2.0 is up to date.")
        }
    }

    @MainActor
    func testUnusableReleasesAreRefused() async {
        let releases = [
            Self.release("v1.3.0", draft: true), Self.release("v1.3.0", prerelease: true),
            Self.release("v1.3.0-beta"), Self.release("vv1.3.0"), Self.release("v1..3"), Self.release("latest"),
            Self.release(""), Self.release("v"),
            Self.release("v1.3.0", asset: "Oro-1.3.0.zip"),
        ]
        for release in releases {
            Stub.answer(release)
            await assertCheckFails(makeUpdater(), "")
        }
    }

    @MainActor
    func testMissingReleaseAndRateLimitAreToldApart() async {
        let updater = makeUpdater()
        Stub.answer(Data(), status: 404)
        await assertCheckFails(updater, "No release of Oro was found.")
        Stub.answer(Data(), status: 403, headers: ["X-RateLimit-Remaining": "0"])
        await assertCheckFails(updater, "limiting requests")
        Stub.answer(Data(), status: 429)
        await assertCheckFails(updater, "limiting requests")
        Stub.answer(Data(), status: 403, headers: ["X-RateLimit-Remaining": "12"])
        await assertCheckFails(updater, "HTTP 403")
    }

    @MainActor
    func testFailedCheckKeepsTheOfferedUpdateAndClearsBusy() async {
        let updater = makeUpdater()
        Stub.answer(Self.release("v1.3.0"))
        _ = await check(updater)
        Stub.answer(Data(), status: 500)
        await assertCheckFails(updater, "HTTP 500")
        XCTAssertEqual(updater.available, "1.3.0")
    }

    // MARK: Redirects

    func testOnlyHTTPSOnAllowedHostsIsAllowed() {
        XCTAssertTrue(Updater.isAllowed(URL(string: "https://release-assets.githubusercontent.com/a")!))
        XCTAssertTrue(Updater.isAllowed(URL(string: "https://github.com/a")!))
        XCTAssertFalse(Updater.isAllowed(URL(string: "http://github.com/a")!))
        XCTAssertFalse(Updater.isAllowed(URL(string: "https://example.com/a")!))
        XCTAssertFalse(Updater.isAllowed(URL(string: "https://github.com.example.com/a")!))
    }

    func testRedirectsAreFollowedOnlyToAllowedHosts() {
        let allowed = RedirectGuard()
        XCTAssertNotNil(redirect(allowed, to: "https://release-assets.githubusercontent.com/a"))
        XCTAssertFalse(allowed.refused)
        for url in ["http://github.com/a", "https://example.com/a"] {
            let guarded = RedirectGuard()
            XCTAssertNil(redirect(guarded, to: url))
            XCTAssertTrue(guarded.refused)
        }
    }

    func testSixthRedirectIsRefused() {
        let guarded = RedirectGuard()
        for _ in 1...5 { XCTAssertNotNil(redirect(guarded, to: "https://github.com/a")) }
        XCTAssertNil(redirect(guarded, to: "https://github.com/a"))
    }

    // MARK: Installing

    @MainActor
    func testDownloadFromAnotherHostIsNeverRequested() async {
        for url in ["http://github.com/Oro-1.3.0.dmg", "https://example.com/Oro-1.3.0.dmg"] {
            Stub.reset()
            Stub.answer(Self.release("v1.3.0", url: url))
            let updater = makeUpdater()
            _ = await check(updater)
            let message = await install(updater)
            XCTAssertTrue(message.contains("somewhere unexpected"), message)
            XCTAssertEqual(Stub.requests.count, 1)
            XCTAssertFalse(updater.busy)
            XCTAssertEqual(updater.available, "1.3.0")
        }
    }

    @MainActor
    func testUnsignedDiskImageIsNeverMounted() async {
        Stub.answer(Self.release("v1.3.0"))
        let commands = Commands(failing: "/usr/bin/codesign")
        let updater = makeUpdater(commands.run)
        _ = await check(updater)
        let message = await install(updater)
        XCTAssertTrue(message.hasPrefix(Updater.failurePrefix), message)
        XCTAssertEqual(commands.paths, ["/usr/bin/codesign"])
        XCTAssertFalse(updater.busy)
    }

    @MainActor
    func testLinkInPlaceOfTheAppIsRefusedAndTheImageDetached() async {
        Stub.answer(Self.release("v1.3.0"))
        let commands = Commands { path, arguments in
            guard path == "/usr/bin/hdiutil", arguments[0] == "attach" else { return }
            let mount = URL(fileURLWithPath: arguments[arguments.count - 2])
            try FileManager.default.createDirectory(at: mount, withIntermediateDirectories: true)
            try FileManager.default.createSymbolicLink(atPath: mount.appendingPathComponent("Oro.app").path,
                                                       withDestinationPath: "/Applications")
        }
        let updater = makeUpdater(commands.run)
        _ = await check(updater)
        let message = await install(updater)
        XCTAssertTrue(message.contains("holds no Oro app"), message)
        XCTAssertFalse(commands.paths.contains("/usr/bin/ditto"))
        XCTAssertEqual(commands.arguments.last?.first, "detach")
    }

    @MainActor
    func testNewerNotarizedOroPassesVerification() async throws {
        let app = try makeApp()
        let commands = Commands()
        try await makeUpdater(commands.run).verify(app, expectedVersion: "1.3.0")
        XCTAssertTrue(commands.arguments[0].contains("-R=anchor apple generic and identifier \"com.quantipixels.oro\""
            + " and certificate leaf[subject.OU] = Y5BT2M29PF"))
    }

    @MainActor
    func testWrongAppOrVersionIsRefused() async throws {
        await assertRefused(try makeApp(identifier: "com.example.other"), "1.3.0", "is not Oro.")
        await assertRefused(try makeApp(version: "1.2.5"), "1.3.0", "newer version")
        await assertRefused(try makeApp(version: "1.1.0"), "1.1.0", "newer version")
        await assertRefused(try makeApp(version: "1.2.0"), "1.2.0", "newer version")
    }

    @MainActor
    func testOtherTeamOrUnnotarizedAppIsRefused() async throws {
        let app = try makeApp()
        await assertRefused(app, "1.3.0", "signed by Quantipixels", Commands(failing: "/usr/bin/codesign"))
        await assertRefused(app, "1.3.0", "not notarized", Commands(assessment: "source=Developer ID"))
        // Only the assessment's source counts, not the same words elsewhere in it.
        await assertRefused(app, "1.3.0", "not notarized", Commands(assessment: "origin=Notarized Developer ID"))
    }

    @MainActor
    func testDiskImageWithoutANotarizedSourceIsNeverMounted() async {
        Stub.answer(Self.release("v1.3.0"))
        let commands = Commands(assessment: "origin=Notarized Developer ID")
        let updater = makeUpdater(commands.run)
        _ = await check(updater)
        let message = await install(updater)
        XCTAssertTrue(message.contains("not notarized"), message)
        XCTAssertEqual(commands.paths, ["/usr/bin/codesign", "/usr/sbin/spctl"])
    }

    @MainActor
    func testUnbundledBuildIsNeverReplaced() async throws {
        let app = try makeApp()
        let folder = app.deletingLastPathComponent()
        let commands = Commands()
        do {
            try await makeUpdater(commands.run).replaceAndRelaunch(with: app, expectedVersion: "1.3.0", target: folder)
            XCTFail("Replaced")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("from Oro.app"), error.localizedDescription)
        }
        XCTAssertEqual(commands.paths, [])
    }

    // MARK: Helpers

    private func makeUpdater(_ runner: @escaping Updater.Runner = Commands().run) -> Updater {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [Stub.self]
        return Updater(session: URLSession(configuration: configuration), current: "1.2.0", runProcess: runner)
    }

    @MainActor
    private func check(_ updater: Updater) async -> String? {
        await withCheckedContinuation { continuation in updater.check { continuation.resume(returning: $0) } }
    }

    @MainActor
    private func notes(_ updater: Updater, _ version: String) async -> String? {
        await withCheckedContinuation { continuation in updater.notes(for: version) { continuation.resume(returning: $0) } }
    }

    @MainActor
    private func install(_ updater: Updater) async -> String {
        await withCheckedContinuation { continuation in updater.install { continuation.resume(returning: $0) } }
    }

    @MainActor
    private func assertCheckFails(_ updater: Updater, _ message: String, line: UInt = #line) async {
        let found = await check(updater)
        XCTAssertNil(found, line: line)
        XCTAssertTrue(updater.status.hasPrefix(Updater.failurePrefix), updater.status, line: line)
        if !message.isEmpty { XCTAssertTrue(updater.status.contains(message), updater.status, line: line) }
        XCTAssertFalse(updater.busy, line: line)
    }

    @MainActor
    private func assertRefused(_ app: URL, _ version: String, _ message: String,
                               _ commands: Commands = Commands(), line: UInt = #line) async {
        do {
            try await makeUpdater(commands.run).verify(app, expectedVersion: version)
            XCTFail("Accepted", line: line)
        } catch {
            XCTAssertTrue(error.localizedDescription.contains(message), error.localizedDescription, line: line)
        }
    }

    private func makeApp(identifier: String = Config.bundleID, version: String = "1.3.0") throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("oro-test-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let app = folder.appendingPathComponent("Oro.app")
        let contents = app.appendingPathComponent("Contents")
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        let info = ["CFBundleIdentifier": identifier, "CFBundleShortVersionString": version]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: contents.appendingPathComponent("Info.plist"))
        return app
    }

    private func redirect(_ guarded: RedirectGuard, to url: String) -> URLRequest? {
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let from = URL(string: "https://github.com/a")!
        let response = HTTPURLResponse(url: from, statusCode: 302, httpVersion: nil, headerFields: nil)!
        nonisolated(unsafe) var followed: URLRequest? // set before the call returns
        guarded.urlSession(session, task: session.dataTask(with: from), willPerformHTTPRedirection: response,
                           newRequest: URLRequest(url: URL(string: url)!)) { followed = $0 }
        return followed
    }

    private static func release(_ tag: String, draft: Bool = false, prerelease: Bool = false,
                                asset: String? = nil, url: String? = nil) -> Data {
        let name = asset ?? "Oro-\(tag.dropFirst()).dmg"
        return try! JSONSerialization.data(withJSONObject: [
            "tag_name": tag, "body": "- Faster", "draft": draft, "prerelease": prerelease,
            "assets": [["name": name, "browser_download_url": url ?? "https://github.com/quantipixels/oro/\(name)"]],
        ])
    }
}

/// Stands in for `codesign`, `spctl`, `hdiutil` and `ditto`, and records what was asked of them.
private final class Commands: @unchecked Sendable {
    private let lock = NSLock()
    private var calls: [(path: String, arguments: [String])] = []
    private let failing: String?
    private let assessment: String
    private let effect: (@Sendable (String, [String]) throws -> Void)?

    init(failing: String? = nil, assessment: String = "source=Notarized Developer ID",
         effect: (@Sendable (String, [String]) throws -> Void)? = nil) {
        self.failing = failing
        self.assessment = assessment
        self.effect = effect
    }

    var paths: [String] { lock.withLock { calls.map(\.path) } }
    var arguments: [[String]] { lock.withLock { calls.map(\.arguments) } }

    var run: Updater.Runner {
        { path, arguments, _, _ in
            self.lock.withLock { self.calls.append((path, arguments)) }
            if path == self.failing { throw UpdateError("failed") }
            try self.effect?(path, arguments)
            return path == "/usr/sbin/spctl" ? self.assessment : ""
        }
    }
}

/// Answers every request with the same response, without the network.
private final class Stub: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    private nonisolated(unsafe) static var response: (body: Data, status: Int, headers: [String: String]) = (Data(), 200, [:])
    private nonisolated(unsafe) static var seen: [URLRequest] = []

    static var requests: [URLRequest] { lock.withLock { seen } }

    static func answer(_ body: Data, status: Int = 200, headers: [String: String] = [:]) {
        lock.withLock { response = (body, status, headers) }
    }

    static func reset() {
        lock.withLock {
            response = (Data(), 200, [:])
            seen = []
        }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let answer = Self.lock.withLock {
            Self.seen.append(request)
            return Self.response
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: answer.status, httpVersion: nil,
                                       headerFields: answer.headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: answer.body)
        client?.urlProtocolDidFinishLoading(self)
    }
}
