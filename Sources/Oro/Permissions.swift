import AVFoundation
import AppKit
import SwiftUI

/// What the Accessibility row can truthfully say: the permission, event posting, and the working hotkey are separate facts.
enum AccessibilityState: Equatable {
    case working
    case notAllowed
    case allowedButHotkeyOff  // macOS says yes but the event tap won't run; the cause is not known (a stale entry after a signing change is one)
    case trustedButCantPost   // macOS says trusted and hotkey runs, but CGPreflightPostEventAccess() is false

    static func of(trusted: Bool, hotkeyRunning: Bool, postEventAccess: Bool = true) -> Self {
        guard trusted else { return .notAllowed }
        guard hotkeyRunning else { return .allowedButHotkeyOff }
        return postEventAccess ? .working : .trustedButCantPost
    }

    /// A log line when the signals disagree, else nil.
    static func disagreement(trusted: Bool, hotkeyRunning: Bool, postEventAccess: Bool = true) -> String? {
        if trusted == hotkeyRunning && (trusted == postEventAccess || !trusted) { return nil }
        return "Accessibility signals disagree: trusted=\(trusted) hotkeyRunning=\(hotkeyRunning) postEventAccess=\(postEventAccess)"
    }
}

/// The steps behind the Fix button, in order.
enum AccessibilityFix {
    case resetEntry, prompt, openList
    static let plan: [AccessibilityFix] = [.resetEntry, .prompt, .openList]
}

/// The two macOS permissions Oro needs: Microphone to hear you, and
/// Accessibility to see the hotkey and paste. Rechecked every second,
/// so Settings updates as soon as you switch one on.
final class Permissions: ObservableObject {
    struct ResetResult: Equatable {
        let succeeded: Bool
        let message: String?
    }

    @Published private(set) var microphone = AVCaptureDevice.authorizationStatus(for: .audio)
    @Published private(set) var accessibility = AccessibilityState.of(trusted: AXIsProcessTrusted(), hotkeyRunning: true,
                                                                      postEventAccess: CGPreflightPostEventAccess())
    @Published private(set) var resetNotice: String?
    /// Set by the app: whether the hotkey's event tap is running. Assumed running until then.
    var hotkeyRunning: () -> Bool = { true }
    /// Whether macOS allows posting synthetic keyboard events. Overridden in tests.
    var postEventAccess: () -> Bool = { CGPreflightPostEventAccess() }
    /// Requests event-posting permission when missing. Overridden in tests.
    var requestPostEventAccess: () -> Bool = { CGRequestPostEventAccess() }
    /// Runs `tccutil reset` for a service and bundle ID. Overridden in tests.
    var runReset: (String, String) -> ResetResult = Permissions.runTccutil
    private var timer: Timer?
    private var settingsVisible = false
    private var lastDisagreement: String?
    private var resetGeneration = 0

    var micAllowed: Bool { microphone == .authorized }
    var allAllowed: Bool { Self.allAllowed(micAllowed: micAllowed, accessibility: accessibility) }
    var isPolling: Bool { timer != nil }

    static func allAllowed(micAllowed: Bool, accessibility: AccessibilityState) -> Bool {
        micAllowed && accessibility == .working
    }

    /// Polls every second while Settings is visible or a permission is missing,
    /// and stops completely while idle with every permission working.
    static func pollingInterval(allAllowed: Bool, settingsVisible: Bool) -> TimeInterval? {
        (!allAllowed || settingsVisible) ? 1 : nil
    }

    init() {
        updatePolling()
    }

    deinit {
        timer?.invalidate()
    }

    /// Enables live 1-second polling while Settings is visible, and turns it off
    /// when Settings closes if every permission is already working.
    func setSettingsVisible(_ visible: Bool) {
        settingsVisible = visible
        if visible {
            refresh()
        } else {
            updatePolling()
        }
    }

    func refresh() {
        let mic = AVCaptureDevice.authorizationStatus(for: .audio)
        let trusted = AXIsProcessTrusted()
        let running = hotkeyRunning()
        let canPost = postEventAccess()
        let ax = AccessibilityState.of(trusted: trusted, hotkeyRunning: running, postEventAccess: canPost)
        if mic != microphone {
            microphone = mic
            resetNotice = nil
        }
        if ax != accessibility {
            accessibility = ax
            resetNotice = nil
        }
        let disagreement = AccessibilityState.disagreement(trusted: trusted, hotkeyRunning: running, postEventAccess: canPost)
        if disagreement != lastDisagreement {
            lastDisagreement = disagreement
            if let disagreement { log(disagreement) }
        }
        updatePolling()
    }

    private func updatePolling() {
        guard let interval = Self.pollingInterval(allAllowed: allAllowed, settingsVisible: settingsVisible) else {
            timer?.invalidate()
            timer = nil
            return
        }
        guard timer == nil else { return }
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in self?.refresh() }
        timer.tolerance = 0.2
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    /// Asks the first time; after a refusal macOS won't ask again, so this opens System Settings.
    func allowMicrophone() {
        if microphone == .notDetermined {
            AVCaptureDevice.requestAccess(for: .audio) { _ in DispatchQueue.main.async { self.refresh() } }
        } else {
            open("Privacy_Microphone")
        }
    }

    /// The Fix button: clear the stale entry, ask again, and open the list to turn Oro on.
    func fixAccessibility() {
        runFixSteps(AccessibilityFix.plan[...])
    }

    private func runFixSteps(_ steps: ArraySlice<AccessibilityFix>) {
        guard let step = steps.first else { return }
        let rest = steps.dropFirst()
        switch step {
        case .resetEntry:
            reset("Accessibility", notifyIfStillAllowed: false) { [weak self] in
                self?.runFixSteps(rest)
            }
        case .prompt:
            _ = requestPostEventAccess()
            let prompt = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
            _ = AXIsProcessTrustedWithOptions([prompt: true] as CFDictionary)
            runFixSteps(rest)
        case .openList:
            open("Privacy_Accessibility")
            runFixSteps(rest)
        }
    }

    /// Clears Oro's entry off the main thread so macOS asks afresh, for a switch that is on but not working.
    func reset(_ service: String, notifyIfStillAllowed: Bool = true, completion: (() -> Void)? = nil) {
        let bundleID = Bundle.main.bundleIdentifier ?? Config.bundleID
        let runner = runReset
        resetGeneration += 1
        let generation = resetGeneration
        resetNotice = nil
        DispatchQueue.global(qos: .userInitiated).async {
            let result = runner(service, bundleID)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.refresh()
                if !result.succeeded {
                    let message = result.message ?? "Could not reset \(service)."
                    self.resetNotice = message
                    log(message)
                    completion?()
                    return
                }
                completion?()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
                    self?.refresh()
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
                    guard let self else { return }
                    self.refresh()
                    if notifyIfStillAllowed, self.resetGeneration == generation, self.isStillAllowed(service) {
                        self.resetNotice = "Reset sent — relaunch \(Brand.name) if macOS still shows Allowed."
                    }
                }
            }
        }
    }

    private func isStillAllowed(_ service: String) -> Bool {
        switch service {
        case "Microphone": return micAllowed
        case "Accessibility": return accessibility == .working
        default: return false
        }
    }

    static func runTccutil(service: String, bundleID: String) -> ResetResult {
        let tccutil = Process()
        tccutil.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
        tccutil.arguments = ["reset", service, bundleID]
        let err = Pipe()
        tccutil.standardOutput = FileHandle.nullDevice
        tccutil.standardError = err
        do {
            try tccutil.run()
        } catch {
            return ResetResult(succeeded: false, message: "Could not reset \(service): \(error.localizedDescription)")
        }
        let errors = err.fileHandleForReading.readDataToEndOfFile()
        tccutil.waitUntilExit()
        guard tccutil.terminationStatus == 0 else {
            let detail = String(decoding: errors, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            let message = detail.isEmpty
                ? "Could not reset \(service) (exit \(tccutil.terminationStatus))."
                : "Could not reset \(service): \(detail)"
            return ResetResult(succeeded: false, message: message)
        }
        return ResetResult(succeeded: true, message: nil)
    }

    private func open(_ pane: String) {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)")!)
    }
}

/// What Settings says of the two permissions, as plain values, so tests and pictures can make any state.
struct PermissionFacts: Equatable {
    var microphone: AVAuthorizationStatus
    var accessibility: AccessibilityState
    var notice: String?

    var micAllowed: Bool { microphone == .authorized }
    /// The count on the sidebar.
    var missing: Int { (micAllowed ? 0 : 1) + (accessibility == .working ? 0 : 1) }
}

extension Permissions {
    var facts: PermissionFacts {
        PermissionFacts(microphone: microphone, accessibility: accessibility, notice: resetNotice)
    }
}

struct PermissionsPage: View {
    let facts: PermissionFacts
    let permissions: Permissions

    var body: some View {
        SettingsGroup(footer: [facts.notice, guide]  // the guide is empty with nothing missing
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n")) {
            row("Microphone", "To hear you.", allowed: facts.micAllowed,
                button: facts.microphone == .notDetermined ? "Allow" : "Open Settings…",
                action: permissions.allowMicrophone) { permissions.reset("Microphone") }
            SettingsLine()
            row("Accessibility", "To see the hotkey and paste.", allowed: facts.accessibility == .working,
                trouble: facts.accessibility == .allowedButHotkeyOff ? "Hotkey isn't running"
                    : facts.accessibility == .trustedButCantPost ? "Trusted, can't post shortcuts" : nil,
                button: "Fix…", action: permissions.fixAccessibility) { permissions.reset("Accessibility") }
        }
    }

    /// macOS 27 renamed the list that holds Accessibility.
    static var accessibilityList: String {
        ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27
            ? "Privacy & Security → Device Control and Data Access"
            : "Privacy & Security → Accessibility"
    }

    private var guide: String {
        var steps: [String] = []
        if !facts.micAllowed && facts.microphone != .notDetermined {
            steps.append("Microphone: in the list that opens, turn on \(Brand.name).")
        }
        switch facts.accessibility {
        case .working: break
        case .notAllowed:
            steps.append("Accessibility: click Fix…, then turn on \(Brand.name) in \(Self.accessibilityList).")
        case .allowedButHotkeyOff:
            steps.append("Accessibility: click Fix…, then turn \(Brand.name) back on in \(Self.accessibilityList). macOS may be holding an old entry.")
        case .trustedButCantPost:
            steps.append("Accessibility: click Fix… to allow event posting, then turn \(Brand.name) back on in \(Self.accessibilityList).")
        }
        return steps.joined(separator: "\n")
    }

    private func row(_ title: String, _ why: String, allowed: Bool, trouble: String? = nil, button: String,
                     action: @escaping () -> Void, reset: @escaping () -> Void) -> some View {
        SettingsRow(title: title, note: why) {
            HStack(spacing: Design.Space.s) {
                if allowed {
                    Label("Allowed", systemImage: "checkmark").foregroundStyle(Design.Colour.allowed)
                        .accessibilityLabel("\(title) allowed")
                    Button("Reset", action: reset)
                        .help("Turn \(title) off for \(Brand.name) so macOS asks again")
                        .accessibilityLabel("Reset \(title)")
                } else {
                    Image(systemName: "exclamationmark.triangle").foregroundStyle(Design.Colour.warn)
                        .accessibilityLabel("\(title) not allowed")
                    if let trouble { Text(trouble).foregroundStyle(Design.Colour.secondary) }
                    Button(button, action: action).buttonStyle(CapsuleButtonStyle(filled: true))
                        .accessibilityLabel("\(button) \(title)")
                }
            }
        }
    }
}
