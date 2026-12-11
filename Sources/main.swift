import AppKit
import ApplicationServices
import Foundation

// skyfree: a self-contained computer-use MCP server for macOS.
// Newline-delimited JSON-RPC on stdin/stdout, Accessibility for reads, CGEvent for input.
// No network calls, no login, no helper process.

let SKYFREE_VERSION = "1.0.0"
let PROTOCOL_VERSION = "2024-11-05"

/// Diagnostics go to stderr. stdout belongs to JSON-RPC and nothing else may touch it.
func log(_ message: String) {
    FileHandle.standardError.write(Data(("skyfree: " + message + "\n").utf8))
}

signal(SIGPIPE, SIG_IGN)

let KEYCODES: [String: CGKeyCode] = [
    "return": 36, "enter": 36, "tab": 48, "space": 49, "delete": 51, "backspace": 51,
    "escape": 53, "esc": 53, "left": 123, "right": 124, "down": 125, "up": 126,
    "home": 115, "end": 119, "pageup": 116, "pagedown": 121, "forwarddelete": 117,
    // ANSI letters, digits and punctuation: without these a plain "n" resolved to
    // nothing and press_key returned silently.
    "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9,
    "b": 11, "q": 12, "w": 13, "e": 14, "r": 15, "y": 16, "t": 17, "o": 31, "u": 32,
    "i": 34, "p": 35, "l": 37, "j": 38, "k": 40, "n": 45, "m": 46,
    "1": 18, "2": 19, "3": 20, "4": 21, "5": 23, "6": 22, "7": 26, "8": 28, "9": 25, "0": 29,
    "-": 27, "=": 24, "[": 33, "]": 30, ";": 41, "'": 39, ",": 43, ".": 47, "/": 44,
    "\\": 42, "`": 50,
]

var elementCache: [String: [Int: (AXUIElement, CGRect)]] = [:]
var captureKey: String? = nil
let SHIFTEDCHARS: Set<Character> = ["!", "@", "#", "$", "%", "^", "&", "*", "(", ")", "_",
                                    "+", "{", "}", "|", ":", "\"", "<", ">", "?", "~"]

func axAttr(_ el: AXUIElement, _ attr: String) -> AnyObject? {
    var v: AnyObject?
    return AXUIElementCopyAttributeValue(el, attr as CFString, &v) == .success ? v : nil
}

func axString(_ el: AXUIElement, _ attr: String) -> String {
    (axAttr(el, attr) as? String) ?? ""
}

func axPoint(_ el: AXUIElement, _ attr: String) -> CGPoint? {
    guard let v = axAttr(el, attr), CFGetTypeID(v) == AXValueGetTypeID() else { return nil }
    var p = CGPoint.zero
    return AXValueGetValue(v as! AXValue, .cgPoint, &p) ? p : nil
}

func axSize(_ el: AXUIElement, _ attr: String) -> CGSize? {
    guard let v = axAttr(el, attr), CFGetTypeID(v) == AXValueGetTypeID() else { return nil }
    var s = CGSize.zero
    return AXValueGetValue(v as! AXValue, .cgSize, &s) ? s : nil
}

func appElement(_ name: String) -> (AXUIElement, String, pid_t)? {
    let target = name.lowercased()
    for a in NSWorkspace.shared.runningApplications {
        guard let n = a.localizedName, let b = a.bundleIdentifier else { continue }
        if n.lowercased() == target || b.lowercased() == target {
            return (AXUIElementCreateApplication(a.processIdentifier), n, a.processIdentifier)
        }
    }
    for a in NSWorkspace.shared.runningApplications {
        guard let n = a.localizedName else { continue }
        if n.lowercased().contains(target) {
            return (AXUIElementCreateApplication(a.processIdentifier), n, a.processIdentifier)
        }
    }
    return nil
}

func describe(_ el: AXUIElement, depth: Int, budget: inout Int, index: inout Int) -> [String] {
    if budget <= 0 { return [] }
    budget -= 1
    index += 1
    let role = axString(el, kAXRoleAttribute)
    let title = axString(el, kAXTitleAttribute)
    let value = axString(el, kAXValueAttribute)
    let desc = axString(el, kAXDescriptionAttribute)
    let ident = axString(el, kAXIdentifierAttribute)
    let here = index
    if let k = captureKey, let p = axPoint(el, kAXPositionAttribute), let s = axSize(el, kAXSizeAttribute) {
        elementCache[k, default: [:]][here] = (el, CGRect(origin: p, size: s))
    }
    var line = "[\(index)] " + String(repeating: "  ", count: depth) + role
    if !title.isEmpty { line += " \"\(title.prefix(60))\"" }
    if !value.isEmpty { line += " value=\"\(value.prefix(60))\"" }
    if !desc.isEmpty { line += " desc=\(desc)" }
    if !ident.isEmpty { line += " id=\(ident)" }
    if let p = axPoint(el, kAXPositionAttribute), let s = axSize(el, kAXSizeAttribute) {
        line += " @(\(Int(p.x)),\(Int(p.y))) \(Int(s.width))x\(Int(s.height))"
    }
    var out = [line]
    if let kids = axAttr(el, kAXChildrenAttribute) as? [AXUIElement] {
        for k in kids.prefix(40) {
            out += describe(k, depth: depth + 1, budget: &budget, index: &index)
            if budget <= 0 { break }
        }
    }
    return out
}

func listApps() -> String {
    NSWorkspace.shared.runningApplications
        .filter { $0.activationPolicy != .prohibited }
        .compactMap { a -> String? in
            guard let n = a.localizedName else { return nil }
            let b = a.bundleIdentifier ?? "?"
            let front = NSWorkspace.shared.frontmostApplication?.processIdentifier == a.processIdentifier
            let policy: String
            switch a.activationPolicy {
            case .regular: policy = ""
            case .accessory: policy = " [background]"
            default: policy = " [agent]"
            }
            return "\(n) — \(b) pid=\(a.processIdentifier)\(front ? " [frontmost]" : "")\(policy)"
        }
        .sorted()
        .joined(separator: "\n")
}

func appState(_ name: String, maxElements: Int) -> String {
    guard let (el, real, pid) = appElement(name) else { return "no such app: \(name)" }
    return appStateInner(el, real, pid, maxElements)
}

func appStateInner(_ el: AXUIElement, _ real: String, _ pid: pid_t, _ maxElements: Int) -> String {
    // Bound every AX call so one wedged app cannot hang the whole server.
    AXUIElementSetMessagingTimeout(el, 3.0)
    let trusted = AXIsProcessTrusted()
    var budget = max(maxElements, 10)
    var index = 0
    captureKey = "\(pid)"
    elementCache["\(pid)"] = [:]
    defer { captureKey = nil }
    var lines: [String] = []
    index += 1
    lines.append("[\(index)] AXApplication \"\(real)\"")
    // Windows before the menu bar: a large menu would otherwise eat the budget
    // and the caller would never see the window it asked about.
    if let wins = axAttr(el, kAXWindowsAttribute) as? [AXUIElement], !wins.isEmpty {
        for w in wins {
            if budget <= 0 { break }
            lines += describe(w, depth: 1, budget: &budget, index: &index)
        }
        if budget > 0, let mbRaw = axAttr(el, kAXMenuBarAttribute),
           CFGetTypeID(mbRaw) == AXUIElementGetTypeID() {
            let mb = mbRaw as! AXUIElement
            var mbBudget = min(30, budget)
            lines += describe(mb, depth: 1, budget: &mbBudget, index: &index)
        }
    } else if let kids = axAttr(el, kAXChildrenAttribute) as? [AXUIElement] {
        for k in kids {
            if budget <= 0 { break }
            lines += describe(k, depth: 1, budget: &budget, index: &index)
        }
    }
    let head = "app: \(real) pid=\(pid) ax_trusted=\(trusted) elements=\(lines.count)"
    if lines.count <= 1 && !trusted { return head + "\n(no Accessibility grant for this binary)" }
    return head + "\n" + lines.joined(separator: "\n")
}

func frontWindow(of app: String) -> (AXUIElement, CGPoint, CGSize)? {
    guard let (el, _, _) = appElement(app) else { return nil }
    guard let wins = axAttr(el, kAXWindowsAttribute) as? [AXUIElement], let w = wins.first else { return nil }
    guard let p = axPoint(w, kAXPositionAttribute), let s = axSize(w, kAXSizeAttribute) else { return nil }
    return (w, p, s)
}

func post(_ type: CGEventType, _ p: CGPoint, _ button: CGMouseButton = .left, clicks: Int64 = 1) {
    let e = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: p, mouseButton: button)
    e?.setIntegerValueField(.mouseEventClickState, value: clicks)
    e?.post(tap: .cghidEventTap)
}

func clampToScreens(_ p: CGPoint) -> CGPoint {
    let bounds = NSScreen.screens.reduce(CGRect.null) { $0.union($1.frame) }
    guard !bounds.isNull else { return p }
    return CGPoint(x: min(max(p.x, bounds.minX), bounds.maxX - 1),
                   y: min(max(p.y, bounds.minY), bounds.maxY - 1))
}

func click(_ x: Double, _ y: Double, count: Int) {
    let p = clampToScreens(CGPoint(x: x, y: y))
    post(.mouseMoved, p)
    usleep(50_000)
    for i in 1...max(count, 1) {
        post(.leftMouseDown, p, clicks: Int64(i))
        usleep(40_000)
        post(.leftMouseUp, p, clicks: Int64(i))
        usleep(40_000)
    }
}

func clickButton(_ x: Double, _ y: Double, button: CGMouseButton) {
    let p = CGPoint(x: x, y: y)
    let down: CGEventType = button == .right ? .rightMouseDown : .otherMouseDown
    let up: CGEventType = button == .right ? .rightMouseUp : .otherMouseUp
    post(.mouseMoved, p)
    usleep(50_000)
    post(down, p, button)
    usleep(60_000)
    post(up, p, button)
}

func drag(_ x1: Double, _ y1: Double, _ x2: Double, _ y2: Double) {
    let a = CGPoint(x: x1, y: y1), b = CGPoint(x: x2, y: y2)
    post(.mouseMoved, a)
    usleep(60_000)
    post(.leftMouseDown, a)
    usleep(80_000)
    let steps = 12
    for i in 1...steps {
        let t = Double(i) / Double(steps)
        let p = CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
        post(.leftMouseDragged, p)
        usleep(12_000)
    }
    post(.leftMouseUp, b)
}

func scroll(_ x: Double, _ y: Double, _ lines: Int) {
    post(.mouseMoved, CGPoint(x: x, y: y))
    usleep(30_000)
    let e = CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1,
                    wheel1: Int32(lines), wheel2: 0, wheel3: 0)
    e?.location = CGPoint(x: x, y: y)
    e?.post(tap: .cghidEventTap)
}

func activateApp(_ name: String) {
    guard !name.isEmpty else { return }
    let target = NSWorkspace.shared.runningApplications.first {
        ($0.localizedName ?? "").caseInsensitiveCompare(name) == .orderedSame || $0.bundleIdentifier == name
    }
    guard let app = target else { return }
    if #available(macOS 14.0, *) { app.activate() } else { app.activate(options: .activateIgnoringOtherApps) }
    // Keystrokes go to whatever is frontmost, so give the switch time to land.
    usleep(250_000)
}

func typeText(_ s: String) {
    let src = CGEventSource(stateID: .hidSystemState)
    // Prefer real keycode events: virtualKey 0 + a Unicode string is ignored by
    // several AppKit text views, while keycode events land everywhere.
    for ch in s {
        let lower = String(ch).lowercased()
        if let code = KEYCODES[lower], code != 0 || lower == "a" {
            let needsShift = ch.isUppercase || SHIFTEDCHARS.contains(ch)
            var flags: CGEventFlags = []
            if needsShift { flags.insert(.maskShift) }
            if let down = CGEvent(keyboardEventSource: src, virtualKey: code, keyDown: true) {
                down.flags = flags
                down.post(tap: .cghidEventTap)
            }
            if let up = CGEvent(keyboardEventSource: src, virtualKey: code, keyDown: false) {
                up.flags = flags
                up.post(tap: .cghidEventTap)
            }
        } else {
            var c = Array(String(ch).utf16)[0]
            if let down = CGEvent(keyboardEventSource: src, virtualKey: 0, keyDown: true) {
                down.keyboardSetUnicodeString(stringLength: 1, unicodeString: &c)
                down.post(tap: .cghidEventTap)
            }
            if let up = CGEvent(keyboardEventSource: src, virtualKey: 0, keyDown: false) {
                up.keyboardSetUnicodeString(stringLength: 1, unicodeString: &c)
                up.post(tap: .cghidEventTap)
            }
        }
        usleep(4_000)
    }
}

func pressKey(_ name: String, mods: [String]) {
    // Accept both mods=[...] and "cmd+shift+n" style keys.
    var parts = name.split(separator: "+").map { String($0) }
    var keyName = name.lowercased()
    var allMods = mods
    if parts.count > 1 {
        keyName = parts.removeLast().lowercased()
        allMods += parts
    }
    let key = keyName
    let src = CGEventSource(stateID: .hidSystemState)
    var flags: CGEventFlags = []
    for m in allMods.map({ $0.lowercased() }) {
        switch m {
        case "cmd", "command", "super": flags.insert(.maskCommand)
        case "shift": flags.insert(.maskShift)
        case "alt", "option": flags.insert(.maskAlternate)
        case "ctrl", "control": flags.insert(.maskControl)
        default: break
        }
    }
    guard let code = KEYCODES[key] ?? UInt16(key).flatMap({ CGKeyCode(exactly: $0) }) else { return }
    if let down = CGEvent(keyboardEventSource: src, virtualKey: code, keyDown: true) {
        down.flags = flags
        down.post(tap: .cghidEventTap)
    }
    usleep(20_000)
    if let up = CGEvent(keyboardEventSource: src, virtualKey: code, keyDown: false) {
        up.flags = flags
        up.post(tap: .cghidEventTap)
    }
}

func screenshot() -> (String, String)? {
    let path = "/tmp/skyfree-shot.png"
    try? FileManager.default.removeItem(atPath: path)
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
    p.arguments = ["-x", "-t", "png", path]
    try? p.run()
    p.waitUntilExit()
    guard let data = FileManager.default.contents(atPath: path) else { return nil }
    return (data.base64EncodedString(), path)
}

// MARK: - element index support (parity with the Codex surface)

func cachedElement(_ app: String, _ idx: Int) -> (AXUIElement, CGRect)? {
    guard let (el, real, pid) = appElement(app) else { return nil }
    let key = "\(pid)"
    if elementCache[key]?.isEmpty ?? true { _ = appStateInner(el, real, pid, 400) }
    return elementCache[key]?[idx]
}

func scrollAt(_ p: CGPoint, direction: String, pages: Double) {
    let amount = Int32(max(1, Int(pages * 10)))
    let (h, v): (Int32, Int32)
    switch direction.lowercased() {
    case "up": (h, v) = (0, amount)
    case "down": (h, v) = (0, -amount)
    case "left": (h, v) = (amount, 0)
    case "right": (h, v) = (-amount, 0)
    default: (h, v) = (0, -amount)
    }
    let e = CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 2, wheel1: v, wheel2: h, wheel3: 0)
    e?.location = p
    e?.post(tap: .cghidEventTap)
}

let tools: [[String: Any]] = [
    ["name": "list_apps", "description": "List running applications.",
     "inputSchema": ["type": "object", "properties": [:]]],
    ["name": "get_app_state",
     "description": "Accessibility tree of an app as text, with element indices and frames.",
     "inputSchema": ["type": "object",
                     "properties": ["app": ["type": "string"],
                                    "max_elements": ["type": "integer"]],
                     "required": ["app"]]],
    ["name": "click",
     "description": "Click an element by index from get_app_state, or a point in screen coordinates.",
     "inputSchema": ["type": "object",
                     "properties": ["app": ["type": "string"],
                                    "element_index": ["type": "string"],
                                    "x": ["type": "number"], "y": ["type": "number"],
                                    "click_count": ["type": "integer"],
                                    "count": ["type": "integer"],
                                    "mouse_button": ["type": "string"]],
                     "required": []]],
    ["name": "drag",
     "description": "Drag from one point to another.",
     "inputSchema": ["type": "object",
                     "properties": ["app": ["type": "string"],
                                    "from_x": ["type": "number"], "from_y": ["type": "number"],
                                    "to_x": ["type": "number"], "to_y": ["type": "number"]],
                     "required": ["from_x", "from_y", "to_x", "to_y"]]],
    ["name": "scroll",
     "description": "Scroll an element or a point. direction: up, down, left, right.",
     "inputSchema": ["type": "object",
                     "properties": ["app": ["type": "string"],
                                    "element_index": ["type": "string"],
                                    "x": ["type": "number"], "y": ["type": "number"],
                                    "direction": ["type": "string"],
                                    "pages": ["type": "number"],
                                    "lines": ["type": "integer"]],
                     "required": []]],
    ["name": "type_text",
     "description": "Type literal text into the focused control.",
     "inputSchema": ["type": "object",
                     "properties": ["app": ["type": "string"], "text": ["type": "string"]],
                     "required": ["text"]]],
    ["name": "press_key",
     "description": "Press a key by name, with optional modifiers.",
     "inputSchema": ["type": "object",
                     "properties": ["app": ["type": "string"],
                                    "key": ["type": "string"],
                                    "mods": ["type": "array", "items": ["type": "string"]]],
                     "required": ["key"]]],
    ["name": "set_value",
     "description": "Set the value of a settable accessibility element.",
     "inputSchema": ["type": "object",
                     "properties": ["app": ["type": "string"],
                                    "element_index": ["type": "string"],
                                    "value": ["type": "string"]],
                     "required": ["app", "element_index", "value"]]],
    ["name": "select_text",
     "description": "Select text inside an element, or place the cursor before or after it.",
     "inputSchema": ["type": "object",
                     "properties": ["app": ["type": "string"],
                                    "element_index": ["type": "string"],
                                    "text": ["type": "string"],
                                    "prefix": ["type": "string"],
                                    "suffix": ["type": "string"],
                                    "selection": ["type": "string"]],
                     "required": ["app", "element_index", "text"]]],
    ["name": "perform_secondary_action",
     "description": "Invoke a secondary accessibility action exposed by an element.",
     "inputSchema": ["type": "object",
                     "properties": ["app": ["type": "string"],
                                    "element_index": ["type": "string"],
                                    "action": ["type": "string"]],
                     "required": ["app", "element_index", "action"]]],
    ["name": "screenshot",
     "description": "Capture the screen and return it as an image.",
     "inputSchema": ["type": "object", "properties": [:]]],
    ["name": "window_frame",
     "description": "Frame of an app's front window, in points.",
     "inputSchema": ["type": "object", "properties": ["app": ["type": "string"]],
                     "required": ["app"]]],
]
func numOr(_ a: [String: Any], _ k: String, _ d: Double) -> Double {
    if a[k] == nil { return d }
    return num(a, k)
}

// Tool annotations, matching the MCP hints the Codex server publishes. Hosts are free
// to ignore them; none of mine read them today, so they change no behaviour here.
func annotatedTools() -> [[String: Any]] {
    let readOnly: Set<String> = ["list_apps", "get_app_state", "screenshot", "window_frame"]
    let idempotent: Set<String> = ["list_apps", "get_app_state", "screenshot", "window_frame",
                                   "set_value", "select_text", "press_key"]
    return tools.map { entry in
        var t = entry
        let n = t["name"] as? String ?? ""
        t["annotations"] = ["readOnlyHint": readOnly.contains(n),
                            "destructiveHint": !readOnly.contains(n),
                            "idempotentHint": idempotent.contains(n),
                            "openWorldHint": false]
        return t
    }
}

func num(_ a: [String: Any], _ k: String) -> Double {
    if let d = a[k] as? Double { return d }
    if let i = a[k] as? Int { return Double(i) }
    if let s = a[k] as? String, let d = Double(s) { return d }
    return 0
}

func handle(_ req: [String: Any]) -> [String: Any]? {
    let id = req["id"]
    let method = req["method"] as? String ?? ""
    if method == "initialize" {
        if !AXIsProcessTrusted() {
            // Raises the system "wants to control your computer" prompt for this binary.
            let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(opts)
        }
        return ["jsonrpc": "2.0", "id": id as Any,
                "result": ["protocolVersion": PROTOCOL_VERSION,
                           "capabilities": ["tools": ["listChanged": false]],
                           "serverInfo": ["name": "skyfree", "version": SKYFREE_VERSION]]]
    }
    if method == "ping" { return ["jsonrpc": "2.0", "id": id as Any, "result": [:]] }
    if method == "tools/list" { return ["jsonrpc": "2.0", "id": id as Any, "result": ["tools": annotatedTools()]] }
    if method.hasPrefix("notifications/") { return nil }
    if method == "tools/call" {
        let params = req["params"] as? [String: Any] ?? [:]
        let name = params["name"] as? String ?? ""
        let a = params["arguments"] as? [String: Any] ?? [:]
        var text = ""
        var imageData: String? = nil
        switch name {
        case "list_apps": text = listApps()
        case "get_app_state":
            let cap = (a["max_elements"] as? Int) ?? 220
            text = appState(a["app"] as? String ?? "", maxElements: cap)
        case "click":
            let app = a["app"] as? String ?? ""
            if let raw = a["element_index"], let idx = Int("\(raw)"), let (_, r) = cachedElement(app, idx) {
                activateApp(app)
                click(Double(r.midX), Double(r.midY), count: 1)
                text = "clicked element \(idx) at (\(Int(r.midX)),\(Int(r.midY)))"
            } else {
                let btn = (a["mouse_button"] as? String ?? "left").lowercased()
                if btn == "left" {
                    click(num(a, "x"), num(a, "y"), count: (a["click_count"] as? Int) ?? (a["count"] as? Int) ?? 1)
                } else {
                    clickButton(num(a, "x"), num(a, "y"), button: btn == "middle" ? .center : .right)
                }
                text = "clicked"
            }
        case "drag":
            drag(num(a, "from_x"), num(a, "from_y"), num(a, "to_x"), num(a, "to_y"))
            text = "dragged"
        case "scroll":
            let app = a["app"] as? String ?? ""
            let dir = a["direction"] as? String ?? "down"
            if let raw = a["element_index"], let idx = Int("\(raw)"), let (_, r) = cachedElement(app, idx) {
                scrollAt(CGPoint(x: r.midX, y: r.midY), direction: dir, pages: numOr(a, "pages", 1))
                text = "scrolled element \(idx) \(dir)"
            } else if a["x"] != nil {
                scrollAt(CGPoint(x: num(a, "x"), y: num(a, "y")), direction: dir, pages: numOr(a, "pages", 1))
                text = "scrolled \(dir)"
            } else {
                scroll(num(a, "x"), num(a, "y"), (a["lines"] as? Int) ?? 3)
                text = "scrolled"
            }
        case "set_value":
            let app = a["app"] as? String ?? ""
            let raw = a["element_index"] ?? ""
            if let idx = Int("\(raw)"), let (el, _) = cachedElement(app, idx) {
                let ok = AXUIElementSetAttributeValue(el, kAXValueAttribute as CFString, (a["value"] as? String ?? "") as CFTypeRef) == .success
                text = ok ? "value set on \(idx)" : "set_value failed on \(idx)"
            } else { text = "no element \(raw)" }
        case "select_text":
            let app = a["app"] as? String ?? ""
            let raw = a["element_index"] ?? ""
            if let idx = Int("\(raw)"), let (el, _) = cachedElement(app, idx) {
                let want = a["text"] as? String ?? ""
                // AXSelectedText replaces the current selection, or inserts at the caret.
                let ok = AXUIElementSetAttributeValue(el, kAXSelectedTextAttribute as CFString, want as CFTypeRef) == .success
                text = ok ? "selected in \(idx)" : "select_text failed on \(idx)"
            } else { text = "no element \(raw)" }
        case "perform_secondary_action":
            let app = a["app"] as? String ?? ""
            let raw = a["element_index"] ?? ""
            if let idx = Int("\(raw)"), let (el, _) = cachedElement(app, idx) {
                let act = a["action"] as? String ?? ""
                text = AXUIElementPerformAction(el, act as CFString) == .success ? "performed \(act)" : "action failed"
            } else { text = "no element \(raw)" }
        case "type_text":
            activateApp(a["app"] as? String ?? "")
            typeText(a["text"] as? String ?? "")
            text = "typed"
        case "press_key":
            activateApp(a["app"] as? String ?? "")
            pressKey(a["key"] as? String ?? "", mods: (a["mods"] as? [String]) ?? [])
            text = "pressed"
        case "screenshot":
            if let (b64, path) = screenshot() { imageData = b64; text = path } else { text = "capture failed" }
        case "window_frame":
            if let (_, p, s) = frontWindow(of: a["app"] as? String ?? "") {
                text = "x=\(Int(p.x)) y=\(Int(p.y)) w=\(Int(s.width)) h=\(Int(s.height))"
            } else { text = "no window for \(a["app"] as? String ?? "?")" }
        default:
            return ["jsonrpc": "2.0", "id": id as Any,
                    "error": ["code": -32602, "message": "unknown tool: \(name)"]]
        }
        var content: [[String: Any]] = [["type": "text", "text": text]]
        if let data = imageData {
            content.append(["type": "image", "data": data, "mimeType": "image/png"])
        }
        return ["jsonrpc": "2.0", "id": id as Any, "result": ["content": content]]
    }
    if id != nil {
        return ["jsonrpc": "2.0", "id": id as Any,
                "error": ["code": -32601, "message": "unknown method \(method)"]]
    }
    return nil
}

func writeOut(_ obj: [String: Any]) {
    guard let out = try? JSONSerialization.data(withJSONObject: obj),
          let s = String(data: out, encoding: .utf8) else { return }
    FileHandle.standardOutput.write(Data((s + "\n").utf8))
}

func helpText() -> String {
    return """
    skyfree \(SKYFREE_VERSION) — computer-use MCP server for macOS

    Usage:
      skyfree                 speak MCP over stdin/stdout
      skyfree --serve PATH    listen on a unix socket, first connection becomes stdio
      skyfree --doctor        print health facts and exit (2 when Accessibility is missing)
      skyfree --version       print the version
      skyfree --help          print this text

    Accessibility must be granted to this binary, or to the process that launches it.
    """
}

func doctor() -> Int32 {
    let trusted = AXIsProcessTrusted()
    let regular = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }
    print("skyfree \(SKYFREE_VERSION)")
    print("accessibility_trusted: \(trusted)")
    print("screens: \(NSScreen.screens.count)")
    print("regular_apps: \(regular.count)")
    print("parent_pid: \(getppid())")
    if let front = NSWorkspace.shared.frontmostApplication {
        print("frontmost: \(front.localizedName ?? "?")")
    }
    if !trusted {
        log("Accessibility is not granted. System Settings > Privacy & Security > Accessibility,")
        log("then enable this binary or the program that launches it, and restart the caller.")
    }
    return trusted ? 0 : 2
}

let arguments = CommandLine.arguments
if arguments.contains("--version") {
    print(SKYFREE_VERSION)
    exit(0)
}
if arguments.contains("--help") || arguments.contains("-h") {
    print(helpText())
    exit(0)
}
if arguments.contains("--doctor") {
    exit(doctor())
}

// If asked, listen on a unix socket and use the first connection as stdio.
// This lets LaunchServices start us (so we are our own responsible process and
// the Accessibility grant applies) while our client still speaks MCP over a pipe.
if let i = arguments.firstIndex(of: "--serve"), i + 1 < arguments.count {
    let path = arguments[i + 1]
    unlink(path)
    let srv = socket(AF_UNIX, SOCK_STREAM, 0)
    guard srv >= 0 else {
        log("cannot create socket")
        exit(1)
    }
    var addr = sockaddr_un()
    addr.sun_family = sa_family_t(AF_UNIX)
    addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
    _ = path.withCString { cs in
        withUnsafeMutablePointer(to: &addr.sun_path.0) { p in
            p.withMemoryRebound(to: CChar.self, capacity: 104) { dst in
                strncpy(dst, cs, 103)
            }
        }
    }
    let len = socklen_t(MemoryLayout<sockaddr_un>.size)
    let bound = withUnsafePointer(to: &addr) { ap -> Int32 in
        ap.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(srv, $0, len) }
    }
    guard bound == 0 else {
        log("cannot bind \(path)")
        exit(1)
    }
    listen(srv, 4)
    let c = accept(srv, nil, nil)
    if c >= 0 {
        dup2(c, 0)
        dup2(c, 1)
        close(c)
    }
}

while let line = readLine(strippingNewline: true) {
    if line.trimmingCharacters(in: .whitespaces).isEmpty { continue }
    guard let data = line.data(using: .utf8) else { continue }
    guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
        writeOut(["jsonrpc": "2.0", "id": NSNull(),
                  "error": ["code": -32700, "message": "parse error"]])
        continue
    }
    if let resp = handle(obj) { writeOut(resp) }
}
