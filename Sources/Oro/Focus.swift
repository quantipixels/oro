import AppKit

/// The text box that has keyboard focus, read through Accessibility.
struct Focus {
    private let element: AXUIElement
    let app: pid_t
    /// An enabled text field, text area, combo box, or anything whose cursor can be moved. Anything else gets the text on the clipboard.
    let editable: Bool
    let secure: Bool
    /// A plain native field (not inside a web page) that takes text written straight in.
    let native: Bool
    /// Role and frame on screen when the box was read, and its window. Kept because an app that
    /// rebuilds the box stops answering through the old element.
    let place: String?
    let window: AXUIElement?
    /// The window's title, which names the tab or document in Chrome, VS Code and most editors.
    let title: String?

    init(element: AXUIElement, app: pid_t, editable: Bool, secure: Bool, native: Bool,
         place: String?, window: AXUIElement?, title: String?) {
        self.element = element
        self.app = app
        self.editable = editable
        self.secure = secure
        self.native = native
        self.place = place
        self.window = window
        self.title = title
    }

    private static let textRoles: Set<String> = [kAXTextFieldRole as String, kAXTextAreaRole as String, kAXComboBoxRole as String]
    private static let singleLineRoles: Set<String> = [kAXTextFieldRole as String, kAXComboBoxRole as String]
    private static let messagingTimeout: Float = 0.2

    /// The calls a box is read with, so the reading can be tested without another app.
    struct Ask {
        /// Several attributes in one call; nil when the call fails.
        var together: (AXUIElement, [String]) -> [AnyObject]?
        var one: (AXUIElement, String) -> CFTypeRef?
        var settable: (AXUIElement, String) -> Bool

        static let app = Ask(together: { element, names in
            var values: CFArray?
            guard AXUIElementCopyMultipleAttributeValues(element, names as CFArray, [], &values) == .success else { return nil }
            return values as [AnyObject]?
        }, one: { Focus.value($0, $1) }, settable: { element, name in
            var settable = DarwinBoolean(false)
            return AXUIElementIsAttributeSettable(element, name as CFString, &settable) == .success && settable.boolValue
        })

        /// Values by name. A missing one is left out, or is an error or null in its place, so each is
        /// used only after its type is checked. When the one call for them all fails, each is asked
        /// for on its own, so a box is never taken for uneditable because of it.
        func values(_ element: AXUIElement, _ names: [String]) -> [String: CFTypeRef] {
            var found: [String: CFTypeRef] = [:]
            if let values = together(element, names) {
                for (name, value) in zip(names, values) { found[name] = value }
            } else {
                for name in names { found[name] = one(element, name) }
            }
            return found
        }
    }

    /// nil when nothing has focus, or Accessibility isn't allowed.
    static func current() -> Focus? {
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, messagingTimeout)
        if let app = element(value(system, kAXFocusedApplicationAttribute)) {
            AXUIElementSetMessagingTimeout(app, messagingTimeout)
            exposeWebContent(app)
        }
        guard let element = element(value(system, kAXFocusedUIElementAttribute)) else { return nil }
        AXUIElementSetMessagingTimeout(element, messagingTimeout)
        var app: pid_t = 0
        AXUIElementGetPid(element, &app)
        return box(element, app: app)
    }

    /// Reads everything about the focused element.
    static func box(_ element: AXUIElement, app: pid_t, ask: Ask = .app) -> Focus {
        let got = ask.values(element, [kAXRoleAttribute, kAXSubroleAttribute, kAXEnabledAttribute, "AXProtectedContent",
                                       kAXPositionAttribute, kAXSizeAttribute, kAXWindowAttribute, kAXParentAttribute])
        let role = got[kAXRoleAttribute] as? String ?? ""
        let enabled = got[kAXEnabledAttribute] as? Bool ?? true
        let secure = got[kAXSubroleAttribute] as? String == kAXSecureTextFieldSubrole as String
            || got["AXProtectedContent"] as? Bool == true
        // Web editors and some terminals use other roles but still let the cursor be moved.
        let editable = enabled && (textRoles.contains(role) || ask.settable(element, kAXSelectedTextRangeAttribute))
        let window = Self.element(got[kAXWindowAttribute])
        if let window { AXUIElementSetMessagingTimeout(window, messagingTimeout) }
        return Focus(element: element, app: app, editable: editable, secure: secure,
                     native: singleLineRoles.contains(role) && !inWebPage(parent: Self.element(got[kAXParentAttribute]), ask: ask),
                     place: place(role: role, position: got[kAXPositionAttribute], size: got[kAXSizeAttribute]),
                     window: window, title: window.flatMap { ask.one($0, kAXTitleAttribute) as? String })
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

    /// Whether this is the box `other` read. Chrome and Electron apps rebuild a box's Accessibility
    /// object while you speak, so a box in the same window and tab, with the same role in the same place, is the same box.
    /// The tab is told by the window's title, since a new tab can put its box in the same place.
    /// Both readings must report a place, a window and a title; without them only the element itself matches.
    func same(as other: Focus) -> Bool {
        guard app == other.app else { return false }
        if CFEqual(element, other.element) { return true }
        guard let place, place == other.place, let title, title == other.title,
              let window, let otherWindow = other.window else { return false }
        return CFEqual(window, otherWindow)
    }

    /// Role and frame on screen; nil when the app doesn't report a frame, so an unknown box never matches.
    private static func place(role: String, position: CFTypeRef?, size: CFTypeRef?) -> String? {
        guard let position, let size,
              CFGetTypeID(position) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID() else { return nil }
        var point = CGPoint.zero, extent = CGSize.zero
        guard AXValueGetValue(position as! AXValue, .cgPoint, &point), AXValueGetValue(size as! AXValue, .cgSize, &extent),
              extent.width > 0, extent.height > 0 else { return nil }
        return "\(role)@\(point.x),\(point.y),\(extent.width)x\(extent.height)"
    }

    /// Where the cursor is, in UTF-16 units, when the app reports it.
    var caret: Int? {
        guard let value = Self.value(element, kAXSelectedTextRangeAttribute), CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var range = CFRange()
        return AXValueGetValue(value as! AXValue, .cfRange, &range) ? range.location : nil
    }

    /// Writes the text over the selection without touching the clipboard. False when the field won't take it.
    func insert(_ text: String) -> Bool {
        var settable = DarwinBoolean(false)
        guard AXUIElementIsAttributeSettable(element, kAXSelectedTextAttribute as CFString, &settable) == .success,
              settable.boolValue else { return false }
        return AXUIElementSetAttributeValue(element, kAXSelectedTextAttribute as CFString, text as CFString) == .success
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

    /// Chrome and Electron apps (Slack, VS Code, Discord) hide their text boxes until asked.
    private static var answered = Answered()
    private static let answeredLock = NSLock()  // reads can run on two queues
    private static func exposeWebContent(_ app: AXUIElement) {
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

    private static func value(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success ? value : nil
    }

    private static func element(_ value: CFTypeRef?) -> AXUIElement? {
        guard let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }
}
