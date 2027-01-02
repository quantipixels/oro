import AppKit

/// Updates Oro from its GitHub releases over HTTPS. A download is installed only if it is a
/// newer Oro, signed by our Developer ID team and notarized by Apple.
@MainActor
final class Updater: ObservableObject {
    /// Runs a command and returns its stdout, or its stderr when `stderr` is true.
    typealias Runner = @Sendable (_ path: String, _ arguments: [String], _ stderr: Bool, _ timeout: TimeInterval) throws -> String

    /// Starts every status that reports a failure.
    nonisolated static let failurePrefix = "Update failed: "

    @Published var status = ""
    @Published var available: String?
    @Published var busy = false

    let current: String
    private let session: URLSession
    private let runner: Runner
    private var latest: Release?
    private var timer: Timer?

    nonisolated init(
        session: URLSession? = nil,
        current: String = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0",
        runProcess: @escaping Runner = { try Updater.runProcess($0, $1, stderr: $2, timeout: $3) }
    ) {
        self.session = session ?? Self.makeSession()
        self.current = current
        runner = runProcess
    }

    deinit { session.invalidateAndCancel() }

    private nonisolated static func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.waitsForConnectivity = false
        configuration.timeoutIntervalForResource = Config.Update.downloadTimeout
        return URLSession(configuration: configuration)
    }

    /// Checks a minute after launch, then once a day. It only reports; installing waits for a click.
    func startDailyChecks(onFound: @escaping @MainActor (String) -> Void) {
        let check: @Sendable () -> Void = { [weak self] in
            Task { @MainActor [weak self] in self?.check { if let version = $0 { onFound(version) } } }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 60, execute: check)
        let timer = Timer(timeInterval: 24 * 60 * 60, repeats: true) { _ in check() }
        timer.tolerance = 60 * 60
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    /// `done` gets the newer version, or nil when there is none or the check failed.
    func check(done: (@MainActor (String?) -> Void)? = nil) {
        work("Checking…") { [self] in
            let release = try await fetch(Config.Update.latestReleaseURL)
            latest = release
            let newer = Self.isNewer(release.version, than: current)
            return (newer ? "Oro \(release.version) is available." : "Oro \(current) is up to date.",
                    newer ? release.version : nil)
        } finished: { done?($0) }
    }

    /// The release notes for `version`, or nil when they can't be fetched.
    func notes(for version: String, done: @escaping @MainActor (String?) -> Void) {
        Task { done(try? await release(version).notes) }
    }

    /// `failed` gets the failure message, or is never called because Oro restarts.
    func install(failed: (@MainActor (String) -> Void)? = nil) {
        guard let version = available else { return }
        work("Downloading \(version)…") { [self] in
            let folder = Config.Paths.update()
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            defer { try? FileManager.default.removeItem(at: folder) }

            let dmg = folder.appendingPathComponent("Oro-\(version).dmg")
            try await download(try await release(version).dmgURL, to: dmg)
            let app = try await unpack(dmg, into: folder)
            try await verify(app, expectedVersion: version)
            try await replaceAndRelaunch(with: app, expectedVersion: version)
            return ("Installing \(version)…", nil)
        } finished: { [self] _ in
            if status.hasPrefix(Self.failurePrefix) { failed?(status) }
        }
    }

    // MARK: GitHub

    private struct Release {
        let version: String
        let notes: String?
        let dmgURL: URL
    }

    private struct Payload: Decodable {
        struct Asset: Decodable {
            let name: String
            let browser_download_url: URL
        }
        let tag_name: String
        let body: String?
        let draft: Bool
        let prerelease: Bool
        let assets: [Asset]
    }

    /// The cached latest release when it is `version`, otherwise the one tagged so.
    private func release(_ version: String) async throws -> Release {
        if let latest, latest.version == version { return latest }
        let release = try await fetch(Config.Update.releaseTagURL(version: version))
        guard release.version == version else { throw UpdateError("GitHub returned a different release.") }
        return release
    }

    private func fetch(_ url: URL) async throws -> Release {
        var request = try request(url, timeout: Config.Update.apiTimeout)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue(Config.Update.apiVersion, forHTTPHeaderField: "X-GitHub-Api-Version")
        let redirects = RedirectGuard()
        let (data, response) = try await session.data(for: request, delegate: redirects)
        try Self.validate(response, redirects)

        let payload = try JSONDecoder().decode(Payload.self, from: data)
        guard !payload.draft, !payload.prerelease else { throw UpdateError("The latest release isn't final.") }
        let tag = payload.tag_name
        let version = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
        let isNumbered = version.split(separator: ".", omittingEmptySubsequences: false)
            .allSatisfy { !$0.isEmpty && $0.allSatisfy { $0.isASCII && $0.isNumber } }
        guard !version.isEmpty, isNumbered else { throw UpdateError("The release tag \(tag) isn't a version number.") }
        guard let asset = payload.assets.first(where: { $0.name == "Oro-\(version).dmg" }) else {
            throw UpdateError("Release \(version) has no Oro-\(version).dmg.")
        }
        return Release(version: version, notes: payload.body, dmgURL: asset.browser_download_url)
    }

    private func download(_ url: URL, to file: URL) async throws {
        let request = try request(url, timeout: Config.Update.downloadTimeout)
        let redirects = RedirectGuard()
        let (temporary, response) = try await session.download(for: request, delegate: redirects)
        defer { try? FileManager.default.removeItem(at: temporary) }
        try Self.validate(response, redirects)
        try FileManager.default.moveItem(at: temporary, to: file)
    }

    private func request(_ url: URL, timeout: TimeInterval) throws -> URLRequest {
        guard Self.isAllowed(url) else { throw UpdateError("The update points somewhere unexpected.") }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        request.setValue("Oro/\(current)", forHTTPHeaderField: "User-Agent")
        return request
    }

    nonisolated static func isAllowed(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "https"
            && url.host.map { Config.Update.allowedDownloadHosts.contains($0.lowercased()) } == true
    }

    private static func validate(_ response: URLResponse, _ redirects: RedirectGuard) throws {
        guard !redirects.refused else { throw UpdateError("The update was redirected somewhere unexpected.") }
        guard let http = response as? HTTPURLResponse else { throw UpdateError("GitHub sent no HTTP response.") }
        switch http.statusCode {
        case 200: return
        case 404: throw UpdateError("No release of Oro was found.")
        case 429: throw rateLimited
        case 403 where http.value(forHTTPHeaderField: "X-RateLimit-Remaining") == "0": throw rateLimited
        default: throw UpdateError("GitHub answered with HTTP \(http.statusCode).")
        }
    }

    private static var rateLimited: UpdateError {
        UpdateError("GitHub is limiting requests from this network. Try again later.")
    }

    // MARK: Verifying

    private nonisolated static func isNewer(_ version: String, than other: String) -> Bool {
        version.compare(other, options: .numeric) == .orderedDescending
    }

    /// Checks the disk image before mounting it, then copies the app out of it.
    private func unpack(_ dmg: URL, into folder: URL) async throws -> URL {
        try await run("/usr/bin/codesign", ["--verify", "--strict",
            "-R=anchor apple generic and certificate leaf[subject.OU] = \(Config.Update.teamID)", dmg.path])
        let imageAssessment = try await run("/usr/sbin/spctl",
            ["-a", "-vv", "-t", "open", "--context", "context:primary-signature", dmg.path], stderr: true)
        guard imageAssessment.contains("source=Notarized Developer ID") else {
            throw UpdateError("The update is not notarized by Apple.")
        }

        let mount = folder.appendingPathComponent("mount")
        try await run("/usr/bin/hdiutil",
                      ["attach", "-nobrowse", "-readonly", "-noautoopen", "-mountpoint", mount.path, dmg.path])
        let app = folder.appendingPathComponent("Oro.app")
        let copied: Result<Void, Error>
        do {
            let source = mount.appendingPathComponent("Oro.app").path
            // Doesn't follow links, so a link to some other app isn't a directory here.
            let type = try FileManager.default.attributesOfItem(atPath: source)[.type] as? FileAttributeType
            guard type == .typeDirectory else { throw UpdateError("The disk image holds no Oro app.") }
            try await run("/usr/bin/ditto", [source, app.path])
            copied = .success(())
        } catch {
            copied = .failure(error)
        }
        _ = try? await run("/usr/bin/hdiutil", ["detach", "-quiet", mount.path])
        try copied.get()
        return app
    }

    func verify(_ app: URL, expectedVersion: String) async throws {
        let requirement = "anchor apple generic and identifier \"\(Config.bundleID)\""
            + " and certificate leaf[subject.OU] = \(Config.Update.teamID)"
        do {
            try await run("/usr/bin/codesign", ["--verify", "--deep", "--strict", "-R=\(requirement)", app.path])
        } catch {
            throw UpdateError("The update is not Oro signed by Quantipixels.")
        }
        let assessment = try await run("/usr/sbin/spctl", ["-a", "-vv", app.path], stderr: true)
        guard assessment.contains("source=Notarized Developer ID") else { throw UpdateError("The update is not notarized by Apple.") }

        // Read from disk: `Bundle` caches by path, and the staged copy reuses one.
        let plist = try Data(contentsOf: app.appendingPathComponent("Contents/Info.plist"))
        let info = try PropertyListSerialization.propertyList(from: plist, format: nil) as? [String: Any]
        guard info?["CFBundleIdentifier"] as? String == Config.bundleID else { throw UpdateError("The update is not Oro.") }
        guard info?["CFBundleShortVersionString"] as? String == expectedVersion,
              Self.isNewer(expectedVersion, than: current) else {
            throw UpdateError("The update is not the newer version that was offered.")
        }
    }

    // Everything that can fail happens while Oro is still running, so errors show in Settings:
    // the new app is copied next to the old one first. Only then does a detached shell,
    // after Oro quits, swap them, putting the old app back if the swap fails.
    func replaceAndRelaunch(with app: URL, expectedVersion: String, target: URL = Bundle.main.bundleURL) async throws {
        // An unbundled build runs from a plain folder, which the swap would replace with the app.
        guard target.pathExtension == "app" else { throw UpdateError("Oro can only update itself when run from Oro.app.") }
        let parent = target.deletingLastPathComponent()
        guard FileManager.default.isWritableFile(atPath: parent.path) else {
            throw UpdateError("Oro can't write to \(parent.path). Install the update from the DMG instead.")
        }
        let staged = parent.appendingPathComponent(".Oro-update.app")
        let backup = parent.appendingPathComponent(".Oro-previous.app")
        for leftover in [staged, backup] { try? FileManager.default.removeItem(at: leftover) }
        try await run("/usr/bin/ditto", [app.path, staged.path])
        try await verify(staged, expectedVersion: expectedVersion)

        let script = """
            tries=0
            while kill -0 "$4" 2>/dev/null && [ "$tries" -lt 50 ]; do /bin/sleep 0.1; tries=$((tries + 1)); done
            /bin/mv "$1" "$3" || { /usr/bin/open "$1"; exit 1; }
            if /bin/mv "$2" "$1"; then /bin/rm -rf "$3"; else /bin/mv "$3" "$1"; /bin/rm -rf "$2"; fi
            /usr/bin/open "$1"
            """
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", script, "sh", target.path, staged.path, backup.path,
                             String(ProcessInfo.processInfo.processIdentifier)]
        try process.run()
        DispatchQueue.main.async { NSApp.terminate(nil) }
    }

    // MARK: Running

    /// One job at a time. `busy` is cleared before `finished` runs, which may start the next job.
    private func work(_ message: String, _ job: @escaping @MainActor () async throws -> (String, String?),
                      finished: @escaping @MainActor (String?) -> Void) {
        guard !busy else { return }
        busy = true
        status = message
        Task {
            let result: (String, String?)
            do {
                defer { busy = false }
                result = try await job()
                available = result.1
            } catch {
                // A found update stays on offer.
                result = (Self.failurePrefix + error.localizedDescription, nil)
            }
            status = result.0
            finished(result.1)
        }
    }

    /// Runs a command off the main thread and off Swift's own threads, since it blocks.
    @discardableResult
    private func run(_ path: String, _ arguments: [String], stderr: Bool = false, timeout: TimeInterval = 120) async throws -> String {
        let runner = runner
        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(with: Result { try runner(path, arguments, stderr, timeout) })
            }
        }
    }

    @discardableResult
    nonisolated static func runProcess(_ path: String, _ arguments: [String], stderr: Bool = false, timeout: TimeInterval = 120) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        try process.run()

        let group = DispatchGroup()
        var output = Data()
        var errors = Data()

        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            output = out.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }
        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            errors = err.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }

        if exited.wait(timeout: .now() + timeout) == .timedOut {
            process.terminate()
            if exited.wait(timeout: .now() + 2) == .timedOut { kill(process.processIdentifier, SIGKILL) }
            // The pipes stay open: closing one while its reader is still reading raises an exception that quits Oro.
            throw UpdateError("Timed out running \(URL(fileURLWithPath: path).lastPathComponent).")
        }
        group.wait()

        let errorText = String(decoding: errors, as: UTF8.self)
        guard process.terminationStatus == 0 else {
            throw UpdateError(errorText.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return stderr ? errorText : String(decoding: output, as: UTF8.self)
    }
}

/// Lets an update request follow redirects only to the allowed hosts. One per request, so it can count them.
final class RedirectGuard: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var hops = 0
    private var stopped = false
    var refused: Bool { lock.withLock { stopped } }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        let follow = lock.withLock {
            hops += 1
            let allowed = hops <= Config.Update.maxRedirects && request.url.map(Updater.isAllowed) == true
            if !allowed { stopped = true }
            return allowed
        }
        completionHandler(follow ? request : nil)
    }
}

struct UpdateError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}
