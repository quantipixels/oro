import AppKit

/// The text box that has keyboard focus, read through Accessibility.
struct Focus {
    /// Three-state security classification so failed AX reads and app fallbacks are never treated as safe.
    enum Secure: Equatable {
        case no
        case yes
        case unknown
    }

    /// Outcome of attempting direct AX text insertion.
    enum InsertResult: Equatable {
        case inserted
        case rejected
        case timeout
    }

    /// Outcome of attempting `AXPress` on Edit -> Paste (`⌘V`).
    enum MenuPressResult: Equatable {
        case pressed
        case rejected
        case unknown
    }

    private let element: AXUIElement
    let app: pid_t
    /// An enabled text field, text area, combo box, or anything whose cursor can be moved. Anything else gets the text on the clipboard.
    let editable: Bool
    let secure: Secure
    /// A plain native field (not inside a web page) that takes text written straight in.
    let native: Bool
    /// Role and frame on screen when the box was read, and its window. Kept because an app that
    /// rebuilds the box stops answering through the old element.
    let place: String?
    let window: AXUIElement?
    /// The window's title, which names the tab or document in Chrome, VS Code and most editors.
    let title: String?
    /// True when `kAXFocusedUIElementAttribute` was nil and this represents the frontmost app element.
    let isFallback: Bool
    /// Bundle identifier of the app owning this focus, when known.
    let bundleID: String?
    /// Accessibility role string (e.g. `AXTextField`).
    let role: String
    /// Screen frame when reported with positive width and height.
    let frame: CGRect?
    /// Last AXError observed when reading security attributes (for privacy-safe diagnostics).
    let focusError: AXError?

    init(element: AXUIElement, app: pid_t, editable: Bool, secure: Secure, native: Bool,
         place: String?, window: AXUIElement?, title: String?,
         isFallback: Bool = false, bundleID: String? = nil, role: String = "", frame: CGRect? = nil,
         focusError: AXError? = nil) {
        self.element = element
        self.app = app
        self.editable = editable
        self.secure = secure
        self.native = native
        self.place = place
        self.window = window
        self.title = title
        self.isFallback = isFallback
        self.bundleID = bundleID
        self.role = role
        self.frame = frame
        self.focusError = focusError
    }

    /// Finder desktop is identified by `com.apple.finder` with no focused window.
    var isFinderDesktop: Bool {
        bundleID == "com.apple.finder" && window == nil
    }

    /// True when this is an app fallback whose window and title are both unreadable.
    var hasUnreadableWindowAndTitle: Bool {
        isFallback && window == nil && Self.normalizeTitle(title) == nil
    }

    private static let textRoles: Set<String> = [kAXTextFieldRole as String, kAXTextAreaRole as String, kAXComboBoxRole as String]
    private static let singleLineRoles: Set<String> = [kAXTextFieldRole as String, kAXComboBoxRole as String]
    static let messagingTimeout: Float = 0.5

    /// The calls a box is read with, so the reading can be tested without another app.
    struct Ask {
        /// Several attributes in one call; nil when the call fails.
        var together: (AXUIElement, [String]) -> [AnyObject]?
        /// Single attribute read carrying its `AXError` so timeouts/`cannotComplete` stay distinct from missing attributes.
        var one: (AXUIElement, String) -> (value: CFTypeRef?, error: AXError)
        var settable: (AXUIElement, String) -> Bool

        static let app = Ask(together: { element, names in
            var values: CFArray?
            guard AXUIElementCopyMultipleAttributeValues(element, names as CFArray, [], &values) == .success else { return nil }
            return values as [AnyObject]?
        }, one: { Focus.valueWithError($0, $1) }, settable: { element, name in
            var settable = DarwinBoolean(false)
            return AXUIElementIsAttributeSettable(element, name as CFString, &settable) == .success && settable.boolValue
        })

        /// Values by name, plus any non-benign AXError per attribute.
        /// Missing values (`.noValue`, `.attributeUnsupported`, `kCFNull`) do not record an error.
        func valuesWithErrors(_ element: AXUIElement, _ names: [String]) -> (values: [String: CFTypeRef], errors: [String: AXError]) {
            var found: [String: CFTypeRef] = [:]
            var errors: [String: AXError] = [:]
            if let values = together(element, names) {
                for (name, value) in zip(names, values) {
                    found[name] = value
                    if CFGetTypeID(value) == AXValueGetTypeID() {
                        var err = AXError.success
                        if AXValueGetValue(value as! AXValue, .axError, &err),
                           err != .success && err != .noValue && err != .attributeUnsupported {
                            errors[name] = err
                        }
                    }
                }
            } else {
                for name in names {
                    let result = one(element, name)
                    if let val = result.value {
                        found[name] = val
                    }
                    if result.error != .success && result.error != .noValue && result.error != .attributeUnsupported {
                        errors[name] = result.error
                    }
                }
            }
            return (found, errors)
        }

        /// Values by name. A missing one is left out, or is an error or null in its place, so each is
        /// used only after its type is checked. When the one call for them all fails, each is asked
        /// for on its own, so a box is never taken for uneditable because of it.
        func values(_ element: AXUIElement, _ names: [String]) -> [String: CFTypeRef] {
            valuesWithErrors(element, names).values
        }
    }

    /// nil when nothing has focus, or Accessibility isn't allowed.
    /// Falls back to `AXUIElementCreateApplication(frontmostPid)` with `isFallback = true` when
    /// `kAXFocusedUIElementAttribute` is nil.
    static func current() -> Focus? {
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, messagingTimeout)
        if let app = element(value(system, kAXFocusedApplicationAttribute)) {
            AXUIElementSetMessagingTimeout(app, messagingTimeout)
            exposeWebContent(app)
        }
        let frontmost = NSWorkspace.shared.frontmostApplication
        let bundleID = frontmost?.bundleIdentifier
        if let element = element(value(system, kAXFocusedUIElementAttribute)) {
            AXUIElementSetMessagingTimeout(element, messagingTimeout)
            var app: pid_t = 0
            AXUIElementGetPid(element, &app)
            return box(element, app: app, isFallback: false, bundleID: bundleID)
        }
        guard let frontmostPid = frontmost?.processIdentifier else { return nil }
        let appElement = AXUIElementCreateApplication(frontmostPid)
        AXUIElementSetMessagingTimeout(appElement, messagingTimeout)
        return box(appElement, app: frontmostPid, isFallback: true, bundleID: bundleID)
    }

    /// Reads everything about the focused element (or app fallback when `isFallback == true`).
    static func box(_ element: AXUIElement, app: pid_t, ask: Ask = .app,
                    isFallback: Bool = false, bundleID: String? = nil) -> Focus {
        let windowAttr = isFallback ? kAXFocusedWindowAttribute : kAXWindowAttribute
        let (got, errors) = ask.valuesWithErrors(element, [kAXRoleAttribute, kAXSubroleAttribute, kAXEnabledAttribute,
                                                           "AXProtectedContent", kAXPositionAttribute, kAXSizeAttribute,
                                                           windowAttr, kAXParentAttribute])
        let role = got[kAXRoleAttribute] as? String ?? ""
        let enabled = got[kAXEnabledAttribute] as? Bool ?? true
        let focusError = errors[kAXSubroleAttribute] ?? errors["AXProtectedContent"] ?? errors[windowAttr]
        let secure: Secure
        if got[kAXSubroleAttribute] as? String == kAXSecureTextFieldSubrole as String
            || got["AXProtectedContent"] as? Bool == true {
            secure = .yes
        } else if isFallback || errors[kAXSubroleAttribute] != nil || errors["AXProtectedContent"] != nil {
            secure = .unknown
        } else {
            secure = .no
        }
        // Web editors and some terminals use other roles but still let the cursor be moved.
        let editable = !isFallback && enabled && (textRoles.contains(role) || ask.settable(element, kAXSelectedTextRangeAttribute))
        let window = Self.element(got[windowAttr])
        if let window { AXUIElementSetMessagingTimeout(window, messagingTimeout) }
        let parsedFrame = Self.frame(position: got[kAXPositionAttribute], size: got[kAXSizeAttribute])
        let title = window.flatMap { ask.one($0, kAXTitleAttribute).value as? String }
        return Focus(element: element, app: app, editable: editable, secure: secure,
                     native: !isFallback && singleLineRoles.contains(role) && !inWebPage(parent: Self.element(got[kAXParentAttribute]), ask: ask),
                     place: Self.place(role: role, frame: parsedFrame),
                     window: window, title: title,
                     isFallback: isFallback, bundleID: bundleID, role: role, frame: parsedFrame,
                     focusError: focusError)
    }

    /// Lightweight 2-IPC verification right before pasting (`P0-4`): re-reads security, window, and title.
    func verifyForPaste(ask: Ask = .app) -> Focus {
        let windowAttr = isFallback ? kAXFocusedWindowAttribute : kAXWindowAttribute
        let (got, errors) = ask.valuesWithErrors(element, [kAXSubroleAttribute, "AXProtectedContent", windowAttr])
        let focusError = errors[kAXSubroleAttribute] ?? errors["AXProtectedContent"] ?? errors[windowAttr]
        let verifiedSecure: Secure
        if got[kAXSubroleAttribute] as? String == kAXSecureTextFieldSubrole as String
            || got["AXProtectedContent"] as? Bool == true {
            verifiedSecure = .yes
        } else if isFallback || errors[kAXSubroleAttribute] != nil || errors["AXProtectedContent"] != nil {
            verifiedSecure = .unknown
        } else {
            verifiedSecure = .no
        }
        let verifiedWindow = Self.element(got[windowAttr]) ?? (errors[windowAttr] == nil && got[windowAttr] == nil ? nil : window)
        if let verifiedWindow { AXUIElementSetMessagingTimeout(verifiedWindow, Self.messagingTimeout) }
        let verifiedTitle = verifiedWindow.flatMap { ask.one($0, kAXTitleAttribute).value as? String }
        return Focus(element: element, app: app, editable: editable, secure: verifiedSecure, native: native,
                     place: place, window: verifiedWindow, title: verifiedTitle,
                     isFallback: isFallback, bundleID: bundleID, role: role, frame: frame,
                     focusError: focusError)
    }

    /// Rejects a target read from a different PID than the one pinned at key-down.
    static func acceptTarget(_ found: Focus?, pinnedPid: pid_t?) -> Focus? {
        found.flatMap { box in pinnedPid == nil || box.app == pinnedPid ? box : nil }
    }

    /// Finds the first enabled Edit -> Paste (`⌘V`) menu item via the app's AXMenuBar without pressing it.
    func findPasteMenuItem(ask: Ask = .app) -> AXUIElement? {
        let appElement = AXUIElementCreateApplication(app)
        AXUIElementSetMessagingTimeout(appElement, Self.messagingTimeout)
        guard let menuBar = Self.element(ask.one(appElement, kAXMenuBarAttribute).value) else { return nil }
        return Self.findPasteMenuItem(in: menuBar, ask: ask, depth: 0)
    }

    private static func findPasteMenuItem(in node: AXUIElement, ask: Ask, depth: Int) -> AXUIElement? {
        guard depth < 4 else { return nil }
        guard let children = ask.one(node, kAXChildrenAttribute).value as? [AnyObject] else { return nil }
        for raw in children.prefix(80) {
            guard let child = Self.element(raw as CFTypeRef) else { continue }
            AXUIElementSetMessagingTimeout(child, messagingTimeout)
            let vals = ask.values(child, [kAXRoleAttribute, "AXMenuItemCmdChar", "AXMenuItemCmdModifiers", kAXEnabledAttribute])
            let role = vals[kAXRoleAttribute] as? String
            if role == (kAXMenuItemRole as String) {
                let cmdChar = vals["AXMenuItemCmdChar"] as? String
                let cmdMods = vals["AXMenuItemCmdModifiers"] as? Int
                let enabled = vals[kAXEnabledAttribute] as? Bool ?? true
                if cmdChar == "V", cmdMods == 0, enabled {
                    return child
                }
            } else if role == (kAXMenuBarItemRole as String) || role == (kAXMenuRole as String) {
                if let found = findPasteMenuItem(in: child, ask: ask, depth: depth + 1) { return found }
            }
        }
        return nil
    }

    /// Presses a located Edit -> Paste menu item, returning a three-state outcome.
    /// Maps `.cannotComplete` (e.g. IPC timeout) to `.unknown` so callers don't report a hard failure.
    static func pressMenuItem(_ item: AXUIElement, perform: (AXUIElement) -> AXError = {
        AXUIElementPerformAction($0, kAXPressAction as CFString)
    }) -> MenuPressResult {
        switch perform(item) {
        case .success: return .pressed
        case .cannotComplete: return .unknown
        default: return .rejected
        }
    }

    /// Accessibility calls wait on the other app, so they run here, one at a time, never on the main thread.
    private static let queue = DispatchQueue(label: Config.Queue.focus, qos: .userInitiated)

    /// Runs `work` on the Accessibility queue and hands its result back on the main thread.
    /// `now` skips the queue, for reading where you are the moment a take starts,
    /// which must not wait behind an earlier take's paste.
    static func read<T>(now: Bool = false, _ work: @escaping () -> T, then done: @escaping (T) -> Void) {
        (now ? DispatchQueue.global(qos: .userInteractive) : queue).async {
            let result = work()
            DispatchQueue.main.async { done(result) }
        }
    }

    /// Strips leading/trailing unread badge counts `(N)` and dirty dot `●`, then trims whitespace.
    static func normalizeTitle(_ title: String?) -> String? {
        guard var s = title else { return nil }
        s = s.trimmingCharacters(in: .whitespacesAndNewlines)
        while s.hasPrefix("●") {
            s = s.dropFirst().trimmingCharacters(in: .whitespacesAndNewlines)
        }
        while s.hasSuffix("●") {
            s = s.dropLast().trimmingCharacters(in: .whitespacesAndNewlines)
        }
        // Strip leading (N) badge count such as "(3) Slack"
        if s.hasPrefix("("), let close = s.firstIndex(of: ")") {
            let inside = s[s.index(after: s.startIndex)..<close]
            if !inside.isEmpty && inside.allSatisfy(\.isNumber) {
                s = s[s.index(after: close)...].trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        // Strip trailing (N) badge count such as "Inbox (12)"
        if s.hasSuffix(")"), let open = s.lastIndex(of: "(") {
            let inside = s[s.index(after: open)..<s.index(before: s.endIndex)]
            if !inside.isEmpty && inside.allSatisfy(\.isNumber) {
                s = s[..<open].trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        return s.isEmpty ? nil : s
    }

    /// Returns nil when `self` matches `other`, or a privacy-safe refusal reason when it does not.
    ///
    /// - Element-to-element: same `app` + (`CFEqual(element)` OR (`same window` + `same role` + `overlapping frame` + normalized `title`)).
    /// - Any match involving a fallback: NEVER uses `CFEqual(element)`. Requires same `app`, same `window` (`CFEqual`)
    ///   and normalized `title`. Refuses if either read has a window or title the other lacks, or on mismatch.
    ///   When window and title are unreadable in BOTH reads, returns nil (caller must gate unchecked "Sent" on OS guards).
    func sameReason(as other: Focus) -> String? {
        guard app == other.app else { return "pid_mismatch" }
        if !isFallback && !other.isFallback {
            if CFEqual(element, other.element) { return nil }
            guard let window, let otherWindow = other.window else { return "window_missing" }
            guard CFEqual(window, otherWindow) else { return "window_mismatch" }
            guard !role.isEmpty, role == other.role else { return "role_mismatch" }
            guard let frame, let otherFrame = other.frame, frame.intersects(otherFrame) else { return "frame_mismatch" }
            guard let t1 = Self.normalizeTitle(title), let t2 = Self.normalizeTitle(other.title), t1 == t2 else { return "title_mismatch" }
            return nil
        }
        // Fallback-involved comparison: never compare app elements via CFEqual.
        let w1 = window, w2 = other.window
        if (w1 == nil) != (w2 == nil) { return "fallback_window_presence" }
        if let w1, let w2, !CFEqual(w1, w2) { return "fallback_window_mismatch" }
        let t1 = Self.normalizeTitle(title), t2 = Self.normalizeTitle(other.title)
        if (t1 == nil) != (t2 == nil) { return "fallback_title_presence" }
        if let t1, let t2, t1 != t2 { return "fallback_title_mismatch" }
        return nil
    }

    /// Whether this is the box `other` read.
    func same(as other: Focus) -> Bool {
        sameReason(as: other) == nil
    }

    /// Role and frame on screen; nil when the app doesn't report a frame, so an unknown box never matches.
    private static func frame(position: CFTypeRef?, size: CFTypeRef?) -> CGRect? {
        guard let position, let size,
              CFGetTypeID(position) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID() else { return nil }
        var point = CGPoint.zero, extent = CGSize.zero
        guard AXValueGetValue(position as! AXValue, .cgPoint, &point), AXValueGetValue(size as! AXValue, .cgSize, &extent),
              extent.width > 0, extent.height > 0 else { return nil }
        return CGRect(origin: point, size: extent)
    }

    private static func place(role: String, frame: CGRect?) -> String? {
        guard let frame else { return nil }
        return "\(role)@\(frame.origin.x),\(frame.origin.y),\(frame.size.width)x\(frame.size.height)"
    }

    /// Where the cursor is, in UTF-16 units, when the app reports it.
    var caret: Int? {
        guard let value = Self.value(element, kAXSelectedTextRangeAttribute), CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var range = CFRange()
        return AXValueGetValue(value as! AXValue, .cfRange, &range) ? range.location : nil
    }

    /// Character count reported by the element, when available.
    var charCount: Int? {
        Self.value(element, kAXNumberOfCharactersAttribute) as? Int
    }

    /// UTF-16 length of currently selected text, when readable.
    var selectedTextLength: Int? {
        (Self.value(element, kAXSelectedTextAttribute) as? String)?.utf16.count
    }

    /// Writes the text over the selection without touching the clipboard, distinguishing definite rejection from timeout.
    func insertResult(_ text: String) -> InsertResult {
        var settable = DarwinBoolean(false)
        let checkErr = AXUIElementIsAttributeSettable(element, kAXSelectedTextAttribute as CFString, &settable)
        if checkErr == .cannotComplete { return .timeout }
        guard checkErr == .success, settable.boolValue else { return .rejected }
        let setErr = AXUIElementSetAttributeValue(element, kAXSelectedTextAttribute as CFString, text as CFString)
        switch setErr {
        case .success: return .inserted
        case .cannotComplete: return .timeout
        default: return .rejected
        }
    }

    /// Writes the text over the selection without touching the clipboard. False when the field won't take it.
    func insert(_ text: String) -> Bool {
        insertResult(text) == .inserted
    }

    /// Which running apps have already answered the request to show their web text boxes.
    struct Answered {
        /// The start time of each, by process id: a new app can get the id of one that quit.
        private var started: [pid_t: Int] = [:]

        func contains(_ pid: pid_t, started time: Int?) -> Bool { time != nil && started[pid] == time }

        /// Yes and "no such attribute" are final. Anything else, such as an app still starting, is asked again.
        mutating func record(_ pid: pid_t, started time: Int?, _ answer: AXError) {
            if answer == .success || answer == .attributeUnsupported { started[pid] = time }
        }
    }

    /// Warms `AXManualAccessibility` for `pid` (e.g. at key-down before the hold delay)
    /// so Chromium/Electron apps expose their Accessibility tree before dictation ends.
    static func warmWebContent(for pid: pid_t) {
        DispatchQueue.global(qos: .userInteractive).async {
            let app = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(app, messagingTimeout)
            exposeWebContent(app)
        }
    }

    /// Chrome and Electron apps (Slack, VS Code, Discord) hide their text boxes until asked.
    private static var answered = Answered()
    private static let answeredLock = NSLock()  // reads can run on two queues
    static func exposeWebContent(_ app: AXUIElement) {
        var pid: pid_t = 0
        guard AXUIElementGetPid(app, &pid) == .success else { return }
        let started = startTime(of: pid)
        guard answeredLock.withLock({ !answered.contains(pid, started: started) }) else { return }
        let answer = AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        answeredLock.withLock { answered.record(pid, started: started, answer) }
    }

    /// When the process started, in microseconds; nil when it can't be told.
    static func startTime(of pid: pid_t) -> Int? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var query = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&query, u_int(query.count), &info, &size, nil, 0) == 0, size > 0 else { return nil }
        let time = info.kp_proc.p_un.__p_starttime
        return time.tv_sec * 1_000_000 + Int(time.tv_usec)
    }

    /// Web text fields need the app's own paste, even when Accessibility says they can be written.
    private static func inWebPage(parent: AXUIElement?, ask: Ask) -> Bool {
        var next = parent
        for _ in 0..<8 {
            guard let element = next else { return false }
            AXUIElementSetMessagingTimeout(element, messagingTimeout)
            let got = ask.values(element, [kAXRoleAttribute, kAXParentAttribute])
            switch got[kAXRoleAttribute] as? String {
            case "AXWebArea": return true
            case kAXWindowRole, kAXApplicationRole: return false
            default: next = Self.element(got[kAXParentAttribute])
            }
        }
        return true
    }

    private static func valueWithError(_ element: AXUIElement, _ attribute: String) -> (value: CFTypeRef?, error: AXError) {
        var value: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        return error == .success ? (value, .success) : (nil, error)
    }

    private static func value(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
        valueWithError(element, attribute).value
    }

    private static func element(_ value: CFTypeRef?) -> AXUIElement? {
        guard let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }
}
