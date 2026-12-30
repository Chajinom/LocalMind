import Foundation
import os
import CoreDomain
#if os(macOS)
import ApplicationServices
import CoreGraphics
import Carbon.HIToolbox
import AppKit
#endif

// MARK: - Safety Rules & Keycode Helpers (Pure & Unit-Testable)

public enum MacDesktopSafety {
    /// Security-critical apps & password managers that the desktop controller must NEVER read or act on.
    private static let blockedApps: Set<String> = [
        "localmind",
        "securityagent",
        "coreservicesuiagent",
        "keychain access",
        "acceso a llaveros",
        "passwords",
        "contraseñas",
        "1password",
        "1password 7",
        "bitwarden",
        "keepassxc",
        "dashlane",
        "lastpass",
        "authorizationhost",
    ]

    public static func isBlockedApp(_ appName: String) -> Bool {
        let lower = appName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lower.isEmpty else { return false }
        return blockedApps.contains { lower == $0 || lower.contains($0) }
    }

    /// Adapts common Windows/Linux-style LLM shortcuts (`ctrl+c`, `ctrl+v`, `alt+tab`, `f5`)
    /// into native macOS shortcuts unless the active app is a terminal.
    public static func adaptHotkeyForMac(_ spec: String, inTerminal: Bool = false) -> String {
        let trimmed = spec.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !inTerminal else { return trimmed }

        let steps = trimmed.lowercased()
            .replacingOccurrences(of: " ", with: "")
            .split(separator: ",")
            .map(String.init)

        return steps.map { step -> String in
            let parts = step.split(separator: "+").map(String.init).filter { !$0.isEmpty }
            guard let last = parts.last else { return step }
            let mods = Array(parts.dropLast())
            let hasCtrl = mods.contains("ctrl") || mods.contains("control")
            let hasShift = mods.contains("shift")
            let hasOther = mods.contains { !["ctrl", "control", "shift"].contains($0) }

            func withMod(_ m: String, _ k: String) -> String {
                hasShift ? "\(m)+shift+\(k)" : "\(m)+\(k)"
            }

            if hasOther {
                return step == "alt+tab" ? "cmd+tab" : step
            }
            if hasCtrl {
                switch last {
                case "y": return "cmd+shift+z"
                case "home": return withMod("cmd", "up")
                case "end": return withMod("cmd", "down")
                case "left", "right", "backspace": return withMod("alt", last)
                case "enter", "return", "plus", "minus", "=", "-": return withMod("cmd", last)
                default:
                    if last.count == 1, last.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) {
                        if !hasShift && (last == "h" || last == "m") { return step }
                        return withMod("cmd", last)
                    }
                    return step
                }
            } else {
                switch last {
                case "home": return withMod("cmd", "left")
                case "end": return withMod("cmd", "right")
                case "f5" where !hasShift: return "cmd+r"
                default: return step
                }
            }
        }.joined(separator: ", ")
    }

    public static func keyCode(for name: String) -> UInt16? {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch n {
        case "cmd", "command", "super", "meta", "win", "windows": return 55
        case "shift": return 56
        case "alt", "option", "opt": return 58
        case "ctrl", "control": return 59
        case "enter", "return": return 36
        case "tab": return 48
        case "space": return 49
        case "backspace": return 51
        case "esc", "escape": return 53
        case "delete", "del": return 117
        case "home": return 115
        case "end": return 119
        case "pageup", "pgup": return 116
        case "pagedown", "pgdn": return 121
        case "left": return 123
        case "right": return 124
        case "down": return 125
        case "up": return 126
        case "f1": return 122
        case "f2": return 120
        case "f3": return 99
        case "f4": return 118
        case "f5": return 96
        case "f6": return 97
        case "f7": return 98
        case "f8": return 100
        case "f9": return 101
        case "f10": return 109
        case "f11": return 103
        case "f12": return 111
        case "plus", "=": return 24
        case "minus", "-": return 27
        default:
            guard n.count == 1, let ch = n.first else { return nil }
            let map: [Character: UInt16] = [
                "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9,
                "b": 11, "q": 12, "w": 13, "e": 14, "r": 15, "y": 16, "t": 17,
                "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23, "9": 25, "7": 26, "8": 28, "0": 29,
                "]": 30, "o": 31, "u": 32, "[": 33, "i": 34, "p": 35, "l": 37, "j": 38, "'": 39,
                "k": 40, ";": 41, "\\": 42, ",": 43, "/": 44, "n": 45, "m": 46, ".": 47, "`": 50,
            ]
            return map[ch]
        }
    }

    public static func modifierFlag(for keyCode: UInt16) -> UInt64 {
        switch keyCode {
        case 55: return 0x10_0000 // Command
        case 56: return 0x02_0000 // Shift
        case 58: return 0x08_0000 // Option/Alt
        case 59: return 0x04_0000 // Control
        default: return 0
        }
    }
}

#if os(macOS)

// MARK: - Hardware Esc Kill-Switch (Passive CGEventTap)

private final class MacDesktopKillSwitch: @unchecked Sendable {
    static let shared = MacDesktopKillSwitch()
    static let syntheticMagic: Int64 = 0x4C4D_4454 // "LMDT"

    private struct State {
        var started = false
        var armed = false
        var stopped = false
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    func ensureStarted() {
        let shouldStart = state.withLock { s -> Bool in
            if s.started { return false }
            s.started = true
            return true
        }
        guard shouldStart else { return }

        Thread.detachNewThread {
            let mask = CGEventMask(1 << CGEventType.keyDown.rawValue)
            guard let tap = CGEvent.tapCreate(
                tap: .cgSessionEventTap,
                place: .headInsertEventTap,
                options: .listenOnly,
                eventsOfInterest: mask,
                callback: { _, type, event, _ in
                    if type == .keyDown {
                        let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
                        let userData = event.getIntegerValueField(.eventSourceUserData)
                        if keyCode == 53 && userData != MacDesktopKillSwitch.syntheticMagic {
                            MacDesktopKillSwitch.shared.triggerStopIfArmed()
                        }
                    }
                    return Unmanaged.passUnretained(event)
                },
                userInfo: nil
            ) else {
                return
            }
            let src = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
            CFRunLoopAddSource(CFRunLoopGetCurrent(), src, .commonModes)
            CGEvent.tapEnable(tap: tap, enable: true)
            CFRunLoopRun()
        }
    }

    func arm() {
        ensureStarted()
        state.withLock {
            $0.stopped = false
            $0.armed = true
        }
    }

    func disarm() {
        state.withLock {
            $0.armed = false
        }
    }

    var isStopped: Bool {
        state.withLock { $0.stopped }
    }

    fileprivate func triggerStopIfArmed() {
        state.withLock {
            if $0.armed {
                $0.stopped = true
            }
        }
    }
}

// MARK: - Accessibility Tree Controller & Cached Element References

private struct ObservedAXEntry: @unchecked Sendable {
    let id: String
    let role: String
    let name: String
    let rect: CGRect
    let isPassword: Bool
    let element: AXUIElement
}

private final class MacDesktopController: @unchecked Sendable {
    static let shared = MacDesktopController()

    private let cacheLock = OSAllocatedUnfairLock(initialState: [String: ObservedAXEntry]())
    private let wokenPIDs = OSAllocatedUnfairLock(initialState: Set<pid_t>())

    private func isAccessibilityTrusted(prompt: Bool) -> Bool {
        if !prompt {
            return AXIsProcessTrusted()
        }
        let opts = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        return AXIsProcessTrustedWithOptions(opts)
    }

    private func copyAttr(_ el: AXUIElement, _ attr: String) -> CFTypeRef? {
        var out: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, attr as CFString, &out) == .success else { return nil }
        return out
    }

    private func attrString(_ el: AXUIElement, _ attr: String) -> String {
        (copyAttr(el, attr) as? String) ?? ""
    }

    private func attrBool(_ el: AXUIElement, _ attr: String) -> Bool {
        (copyAttr(el, attr) as? Bool) ?? false
    }

    private func attrFrame(_ el: AXUIElement) -> CGRect? {
        guard let posVal = copyAttr(el, kAXPositionAttribute),
              let sizeVal = copyAttr(el, kAXSizeAttribute),
              CFGetTypeID(posVal) == AXValueGetTypeID(),
              CFGetTypeID(sizeVal) == AXValueGetTypeID() else {
            return nil
        }
        var pt = CGPoint.zero
        var sz = CGSize.zero
        let okPos = AXValueGetValue(posVal as! AXValue, .cgPoint, &pt)
        let okSz = AXValueGetValue(sizeVal as! AXValue, .cgSize, &sz)
        guard okPos && okSz else { return nil }
        return CGRect(origin: pt, size: sz)
    }

    private func attrChildren(_ el: AXUIElement, cap: Int = 300) -> [AXUIElement] {
        guard let arr = copyAttr(el, kAXChildrenAttribute) as? [AXUIElement] else { return [] }
        return arr.count > cap ? Array(arr.prefix(cap)) : arr
    }

    private func wakeElectronOrBrowserAccessibility(app: AXUIElement, appName: String) {
        var pid: pid_t = 0
        guard AXUIElementGetPid(app, &pid) == .success else { return }
        let resolvedPID = pid
        let inserted = wokenPIDs.withLock { set -> Bool in
            if set.contains(resolvedPID) { return false }
            if set.count > 64 { set.removeAll() }
            set.insert(resolvedPID)
            return true
        }
        guard inserted else { return }
        let browserish = ["Chrome", "Chromium", "Edge", "Brave", "Vivaldi", "Opera", "Arc", "Electron", "Code", "Cursor", "Slack", "Discord", "Notion"]
            .contains { appName.localizedCaseInsensitiveContains($0) }
        let r1 = AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        let r2 = browserish ? AXUIElementSetAttributeValue(app, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue) : .failure
        if r1 == .success || r2 == .success {
            Thread.sleep(forTimeInterval: 0.45)
        }
    }

    private struct WindowDescriptor {
        let owner: String
        let title: String
        let pid: pid_t
    }

    private func listVisibleWindows() -> [WindowDescriptor] {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return []
        }
        var result: [WindowDescriptor] = []
        for info in list {
            let layer = (info[kCGWindowLayer as String] as? Int) ?? -1
            guard layer == 0 else { continue }
            let owner = (info[kCGWindowOwnerName as String] as? String) ?? ""
            guard !owner.isEmpty, !MacDesktopSafety.isBlockedApp(owner) else { continue }
            let title = (info[kCGWindowName as String] as? String) ?? ""
            let pid = (info[kCGWindowOwnerPID as String] as? pid_t) ?? 0
            if pid > 0 {
                result.append(WindowDescriptor(owner: owner, title: title, pid: pid))
            }
        }
        return result
    }

    private func resolveTargetApp(requestedAppName: String?) -> (app: AXUIElement, name: String, pid: pid_t)? {
        let windows = listVisibleWindows()
        if let req = requestedAppName?.trimmingCharacters(in: .whitespacesAndNewlines), !req.isEmpty {
            if MacDesktopSafety.isBlockedApp(req) { return nil }
            let low = req.lowercased()
            if let hit = windows.first(where: { $0.owner.lowercased() == low })
                ?? windows.first(where: { $0.owner.lowercased().contains(low) || $0.title.lowercased().contains(low) }) {
                let app = AXUIElementCreateApplication(hit.pid)
                AXUIElementSetMessagingTimeout(app, 1.5)
                return (app, hit.owner, hit.pid)
            }
            if let running = NSWorkspace.shared.runningApplications.first(where: {
                ($0.localizedName?.lowercased().contains(low) == true) && !MacDesktopSafety.isBlockedApp($0.localizedName ?? "")
            }) {
                let app = AXUIElementCreateApplication(running.processIdentifier)
                AXUIElementSetMessagingTimeout(app, 1.5)
                return (app, running.localizedName ?? req, running.processIdentifier)
            }
            return nil
        }

        let sys = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(sys, 1.5)
        if let focused = copyAttr(sys, kAXFocusedApplicationAttribute) {
            let app = focused as! AXUIElement
            let name = attrString(app, kAXTitleAttribute)
            if !MacDesktopSafety.isBlockedApp(name) && !name.isEmpty {
                var pid: pid_t = 0
                AXUIElementGetPid(app, &pid)
                return (app, name, pid)
            }
        }

        if let first = windows.first {
            let app = AXUIElementCreateApplication(first.pid)
            AXUIElementSetMessagingTimeout(app, 1.5)
            return (app, first.owner, first.pid)
        }
        return nil
    }

    private func normalizedRole(_ role: String, subrole: String) -> String? {
        switch role {
        case "AXButton", "AXDisclosureTriangle", "AXMenuButton": return "button"
        case "AXCheckBox": return "checkbox"
        case "AXRadioButton": return subrole == "AXTabButton" ? "tab" : "radio"
        case "AXPopUpButton", "AXComboBox": return "combobox"
        case "AXTextField", "AXTextArea", "AXSearchField": return "field"
        case "AXStaticText": return "text"
        case "AXLink": return "link"
        case "AXMenuItem", "AXMenuBarItem": return "menuitem"
        case "AXSlider": return "slider"
        case "AXCell": return "cell"
        case "AXRow", "AXOutlineRow": return "item"
        case "AXWebArea": return "document"
        default: return nil
        }
    }

    func observe(appName: String?, maxItems: Int = 160) -> String {
        if !isAccessibilityTrusted(prompt: false) {
            _ = isAccessibilityTrusted(prompt: true)
            return """
            LocalMind necesita permiso de **Accesibilidad** en macOS para leer los elementos de otras ventanas sin capturas de pantalla.
            Abre **Ajustes del Sistema → Privacidad y Seguridad → Accesibilidad**, activa **LocalMind**, y vuelve a intentarlo.
            """
        }

        if let req = appName, MacDesktopSafety.isBlockedApp(req) {
            return "Bloqueado por seguridad: LocalMind no inspecciona gestores de contraseñas, Llaveros ni su propia ventana."
        }

        guard let target = resolveTargetApp(requestedAppName: appName) else {
            let visible = listVisibleWindows().prefix(10).map { $0.title.isEmpty ? $0.owner : "\($0.owner): \($0.title)" }
            let listText = visible.isEmpty ? "(ninguna ventana externa visible)" : visible.joined(separator: ", ")
            return "No encontré una ventana activa para '\(appName ?? "app frontal")'. Ventanas visibles: \(listText)."
        }

        wakeElectronOrBrowserAccessibility(app: target.app, appName: target.name)

        let windowObj = copyAttr(target.app, kAXFocusedWindowAttribute) ?? copyAttr(target.app, kAXMainWindowAttribute)
        let windowEl = windowObj.map { $0 as! AXUIElement }
        let windowTitle = windowEl.map { attrString($0, kAXTitleAttribute) } ?? ""
        let headerTitle = windowTitle.isEmpty ? target.name : "\(windowTitle) — \(target.name)"
        let winFrame = windowEl.flatMap { attrFrame($0) } ?? .zero

        var stack: [AXUIElement] = []
        if let win = windowEl {
            // Prefer open modal sheet if present
            if let sheet = attrChildren(win, cap: 40).first(where: { attrString($0, kAXRoleAttribute) == "AXSheet" }) {
                stack.append(sheet)
            } else {
                stack.append(win)
            }
        }
        if let barObj = copyAttr(target.app, kAXMenuBarAttribute) {
            let bar = barObj as! AXUIElement
            for menu in attrChildren(bar, cap: 20).reversed() {
                if attrBool(menu, kAXSelectedAttribute) {
                    stack.append(contentsOf: attrChildren(menu, cap: 40))
                }
            }
        }

        var entries: [ObservedAXEntry] = []
        var lines: [String] = []
        var visited = 0
        let itemLimit = max(20, min(260, maxItems))

        while let el = stack.popLast() {
            visited += 1
            if visited > 2_500 || entries.count >= itemLimit { break }

            let role = attrString(el, kAXRoleAttribute)
            let subrole = attrString(el, kAXSubroleAttribute)
            let isPassword = subrole == "AXSecureTextField"

            if let shortRole = normalizedRole(role, subrole: subrole),
               let rect = attrFrame(el),
               rect.width > 2, rect.height > 2 {
                var label = attrString(el, kAXTitleAttribute)
                if label.isEmpty { label = attrString(el, kAXDescriptionAttribute) }
                if label.isEmpty && !isPassword && ["text", "field", "cell"].contains(shortRole) {
                    label = String(attrString(el, kAXValueAttribute).prefix(80))
                }
                if label.isEmpty { label = attrString(el, kAXHelpAttribute) }
                label = label.replacingOccurrences(of: "\n", with: " ")
                    .replacingOccurrences(of: "\r", with: " ")
                    .trimmingCharacters(in: .whitespacesAndNewlines)

                let keep: Bool
                if shortRole == "text" {
                    keep = !label.isEmpty && label.count <= 90
                } else {
                    keep = true
                }

                if keep {
                    let refID = "@e\(entries.count)"
                    let focused = attrBool(el, kAXFocusedAttribute)
                    entries.append(ObservedAXEntry(
                        id: refID,
                        role: shortRole,
                        name: label,
                        rect: rect,
                        isPassword: isPassword,
                        element: el
                    ))
                    let cx = Int(rect.midX.rounded())
                    let cy = Int(rect.midY.rounded())
                    let flags = [
                        focused ? "focused" : nil,
                        isPassword ? "CONTRASEÑA_PROTEGIDA" : nil,
                    ].compactMap { $0 }.joined(separator: ",")
                    let flagStr = flags.isEmpty ? "" : " [\(flags)]"
                    let displayLabel = isPassword ? "<protegido>" : label
                    lines.append("\(refID) \(shortRole) \"\(displayLabel)\" @(\(cx),\(cy))\(flagStr)")
                }
            }

            if !["AXStaticText", "AXImage", "AXButton", "AXCheckBox", "AXRadioButton", "AXTextField", "AXSearchField"].contains(role) {
                let kids = attrChildren(el, cap: 200)
                for k in kids.reversed() {
                    stack.append(k)
                }
            }
        }

        let snapshot = entries
        cacheLock.withLock { map in
            map.removeAll(keepingCapacity: true)
            for e in snapshot {
                map[e.id] = e
            }
        }

        var otherWindows: [String] = []
        for w in listVisibleWindows() where w.owner != target.name {
            let lbl = w.title.isEmpty ? w.owner : "\(w.owner) — \(w.title)"
            if !otherWindows.contains(lbl) && otherWindows.count < 10 {
                otherWindows.append(lbl)
            }
        }

        var output: [String] = [
            "Ventana activa observada: \(headerTitle) (\(Int(winFrame.width))×\(Int(winFrame.height)))",
            "Elementos interactivos (\(entries.count)):"
        ]
        if lines.isEmpty {
            output.append("(No se expusieron elementos accesibles; puedes usar `open_app` o `focus_window` primero.)")
        } else {
            output.append(contentsOf: lines)
        }
        if !otherWindows.isEmpty {
            output.append("\nOtras ventanas abiertas: " + otherWindows.joined(separator: " | "))
        }
        output.append("\nSeguridad: campos de contraseña protegidos y kill-switch físico `Esc` activo.")
        return output.joined(separator: "\n")
    }

    // MARK: - Actions

    private func postSynthetic(_ event: CGEvent?) {
        guard let event else { return }
        event.setIntegerValueField(.eventSourceUserData, value: MacDesktopKillSwitch.syntheticMagic)
        event.post(tap: .cghidEventTap)
    }

    private func clickPoint(x: Double, y: Double, button: String = "left", count: Int = 1) {
        let pt = CGPoint(x: x, y: y)
        postSynthetic(CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: pt, mouseButton: .left))
        Thread.sleep(forTimeInterval: 0.035)
        let (downType, upType, cgBtn): (CGEventType, CGEventType, CGMouseButton) = button == "right"
            ? (.rightMouseDown, .rightMouseUp, .right)
            : (.leftMouseDown, .leftMouseUp, .left)
        for i in 1...max(1, min(3, count)) {
            if MacDesktopKillSwitch.shared.isStopped { return }
            let down = CGEvent(mouseEventSource: nil, mouseType: downType, mouseCursorPosition: pt, mouseButton: cgBtn)
            down?.setIntegerValueField(.mouseEventClickState, value: Int64(i))
            let up = CGEvent(mouseEventSource: nil, mouseType: upType, mouseCursorPosition: pt, mouseButton: cgBtn)
            up?.setIntegerValueField(.mouseEventClickState, value: Int64(i))
            postSynthetic(down)
            postSynthetic(up)
            Thread.sleep(forTimeInterval: 0.05)
        }
    }

    private func typeUnicode(_ text: String) -> Bool {
        var chunk: [UniChar] = []

        func flush() {
            guard !chunk.isEmpty else { return }
            for keyDown in [true, false] {
                if let ev = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: keyDown) {
                    ev.flags = []
                    chunk.withUnsafeBufferPointer { buf in
                        if let base = buf.baseAddress {
                            ev.keyboardSetUnicodeString(stringLength: buf.count, unicodeString: base)
                        }
                    }
                    postSynthetic(ev)
                }
            }
            chunk.removeAll(keepingCapacity: true)
            Thread.sleep(forTimeInterval: 0.012)
        }

        for ch in text {
            if MacDesktopKillSwitch.shared.isStopped { return false }
            if ch == "\r" { continue }
            if ch == "\n" || ch == "\t" {
                flush()
                let code: CGKeyCode = ch == "\n" ? 36 : 48
                postSynthetic(CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true))
                postSynthetic(CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: false))
                Thread.sleep(forTimeInterval: 0.012)
                continue
            }
            chunk.append(contentsOf: ch.utf16)
            if chunk.count >= 16 { flush() }
        }
        flush()
        return true
    }

    private func pressChord(_ spec: String, inTerminal: Bool) -> Bool {
        let adapted = MacDesktopSafety.adaptHotkeyForMac(spec, inTerminal: inTerminal)
        let steps = adapted.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        for step in steps {
            if MacDesktopKillSwitch.shared.isStopped { return false }
            let codes = step.split(separator: "+").compactMap { MacDesktopSafety.keyCode(for: String($0)) }
            guard !codes.isEmpty else { return false }
            let mods = codes.filter { MacDesktopSafety.modifierFlag(for: $0) != 0 }
            let mains = codes.filter { MacDesktopSafety.modifierFlag(for: $0) == 0 }
            var flags: UInt64 = 0
            for m in mods {
                flags |= MacDesktopSafety.modifierFlag(for: m)
                if let ev = CGEvent(keyboardEventSource: nil, virtualKey: m, keyDown: true) {
                    ev.flags = CGEventFlags(rawValue: flags)
                    postSynthetic(ev)
                }
            }
            for k in mains {
                for down in [true, false] {
                    if let ev = CGEvent(keyboardEventSource: nil, virtualKey: k, keyDown: down) {
                        ev.flags = CGEventFlags(rawValue: flags)
                        postSynthetic(ev)
                    }
                }
            }
            for m in mods.reversed() {
                flags &= ~MacDesktopSafety.modifierFlag(for: m)
                if let ev = CGEvent(keyboardEventSource: nil, virtualKey: m, keyDown: false) {
                    ev.flags = CGEventFlags(rawValue: flags)
                    postSynthetic(ev)
                }
            }
            Thread.sleep(forTimeInterval: 0.05)
        }
        return true
    }

    private func isFocusedElementSecureTextField() -> Bool {
        if IsSecureEventInputEnabled() { return true }
        let sys = AXUIElementCreateSystemWide()
        if let focusedObj = copyAttr(sys, kAXFocusedUIElementAttribute) {
            let focused = focusedObj as! AXUIElement
            if attrString(focused, kAXSubroleAttribute) == "AXSecureTextField" {
                return true
            }
        }
        return false
    }

    func execute(
        action: String,
        target: String?,
        elementID: String?,
        text: String?,
        keys: String?,
        x: Double?,
        y: Double?,
        scrollDelta: Int?
    ) -> String {
        if action != "open_app", !isAccessibilityTrusted(prompt: false) {
            _ = isAccessibilityTrusted(prompt: true)
            return "Permiso de Accesibilidad requerido: activa LocalMind en Ajustes del Sistema → Privacidad y Seguridad → Accesibilidad."
        }

        MacDesktopKillSwitch.shared.arm()
        defer { MacDesktopKillSwitch.shared.disarm() }

        switch action.lowercased() {
        case "open_app":
            let raw = (target ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !raw.isEmpty else { return "Error: indica `target` (nombre de app, URL o ruta)." }
            if MacDesktopSafety.isBlockedApp(raw) {
                return "Bloqueado por seguridad: no se permite abrir o controlar '\(raw)'."
            }
            let aliases: [String: String] = [
                "notepad": "TextEdit", "text editor": "TextEdit",
                "calc": "Calculator", "calculator": "Calculator", "calculadora": "Calculator",
                "notes": "Notes", "notas": "Notes",
                "finder": "Finder", "explorer": "Finder",
                "safari": "Safari", "browser": "Safari",
                "chrome": "Google Chrome", "google chrome": "Google Chrome",
                "preview": "Preview", "vista previa": "Preview",
            ]
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            let looksPathOrURL = raw.contains("://") || raw.hasPrefix("/") || raw.hasPrefix("~")
            if looksPathOrURL {
                let expanded = raw.hasPrefix("~") ? NSString(string: raw).expandingTildeInPath : raw
                proc.arguments = [expanded]
            } else {
                let resolved = aliases[raw.lowercased()] ?? raw
                proc.arguments = ["-a", resolved]
            }
            do {
                try proc.run()
                proc.waitUntilExit()
                guard proc.terminationStatus == 0 else {
                    return "macOS no pudo abrir '\(raw)' (código \(proc.terminationStatus))."
                }
                Thread.sleep(forTimeInterval: 0.45)
                return "Abierto correctamente: \(raw). Usa `mac_desktop_observe` para inspeccionar la ventana."
            } catch {
                return "Error al abrir '\(raw)': \(error.localizedDescription)"
            }

        case "focus_window":
            let want = (target ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !want.isEmpty else { return "Error: indica `target` con el nombre de la app o ventana." }
            if MacDesktopSafety.isBlockedApp(want) {
                return "Bloqueado por seguridad: no se puede enfocar '\(want)'."
            }
            let low = want.lowercased()
            guard let hit = listVisibleWindows().first(where: {
                $0.title.lowercased().contains(low) || $0.owner.lowercased().contains(low)
            }) else {
                return "No encontré ninguna ventana abierta que coincida con '\(want)'."
            }
            let app = AXUIElementCreateApplication(hit.pid)
            if let wins = copyAttr(app, kAXWindowsAttribute) as? [AXUIElement],
               let matchingWin = wins.first(where: { attrString($0, kAXTitleAttribute).lowercased().contains(low) }) ?? wins.first {
                AXUIElementPerformAction(matchingWin, kAXRaiseAction as CFString)
                AXUIElementSetAttributeValue(matchingWin, kAXMainAttribute as CFString, kCFBooleanTrue)
            }
            AXUIElementSetAttributeValue(app, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
            Thread.sleep(forTimeInterval: 0.25)
            return "Ventana enfocada: \(hit.owner)\(hit.title.isEmpty ? "" : " — \(hit.title)")."

        case "press":
            guard let ref = elementID?.trimmingCharacters(in: .whitespacesAndNewlines), !ref.isEmpty else {
                return "Error: indica `element_id` (ej. \"@e3\") obtenido con `mac_desktop_observe`."
            }
            guard let entry = cacheLock.withLock({ $0[ref] }) else {
                return "No encontré '\(ref)' en la observación actual. Llama a `mac_desktop_observe` para refrescar."
            }
            if entry.isPassword {
                return "Bloqueado por seguridad: '\(ref)' es un campo de contraseña protegido."
            }
            let axRes = AXUIElementPerformAction(entry.element, kAXPressAction as CFString)
            if axRes == .success {
                Thread.sleep(forTimeInterval: 0.2)
                return "Acción AXPress ejecutada en \(ref) (\(entry.role) \"\(entry.name)\")."
            }
            // Fallback to CGEvent click at element center
            clickPoint(x: entry.rect.midX, y: entry.rect.midY, button: "left", count: 1)
            return "Clic ejecutado en \(ref) (\(entry.role) \"\(entry.name)\") @(\(Int(entry.rect.midX)),\(Int(entry.rect.midY)))."

        case "click", "double_click", "right_click":
            var cx = x
            var cy = y
            if (cx == nil || cy == nil), let ref = elementID, let entry = cacheLock.withLock({ $0[ref] }) {
                if entry.isPassword { return "Bloqueado por seguridad: '\(ref)' es un campo de contraseña." }
                cx = entry.rect.midX
                cy = entry.rect.midY
            }
            guard let px = cx, let py = cy else {
                return "Error: pasa coordenadas `x` e `y` o un `element_id` válido."
            }
            let btn = action.lowercased() == "right_click" ? "right" : "left"
            let cnt = action.lowercased() == "double_click" ? 2 : 1
            clickPoint(x: px, y: py, button: btn, count: cnt)
            return MacDesktopKillSwitch.shared.isStopped
                ? "Acción interrumpida por el usuario (tecla Esc)."
                : "Clic (\(action)) ejecutado en (\(Int(px)), \(Int(py)))."

        case "type":
            guard let payload = text, !payload.isEmpty else {
                return "Error: indica `text` a escribir."
            }
            if let ref = elementID?.trimmingCharacters(in: .whitespacesAndNewlines), !ref.isEmpty {
                guard let entry = cacheLock.withLock({ $0[ref] }) else {
                    return "No encontré '\(ref)' en la observación actual. Llama a `mac_desktop_observe` primero."
                }
                if entry.isPassword {
                    return "Bloqueado por seguridad: LocalMind nunca escribe en campos de contraseña."
                }
                AXUIElementSetAttributeValue(entry.element, kAXFocusedAttribute as CFString, kCFBooleanTrue)
                clickPoint(x: entry.rect.midX, y: entry.rect.midY, button: "left", count: 1)
                Thread.sleep(forTimeInterval: 0.08)
            }
            if isFocusedElementSecureTextField() {
                return "Bloqueado por seguridad: macOS indicó campo seguro/contraseña (`IsSecureEventInputEnabled` / `AXSecureTextField`). LocalMind nunca teclea contraseñas."
            }
            let completed = typeUnicode(payload)
            return completed
                ? "Texto escrito (\(payload.count) caracteres)."
                : "Escritura detenida inmediatamente por el usuario (kill-switch Esc)."

        case "hotkey":
            guard let spec = keys?.trimmingCharacters(in: .whitespacesAndNewlines), !spec.isEmpty else {
                return "Error: indica `keys` (ej. \"cmd+l\", \"enter\", \"cmd+c\")."
            }
            let frontName = resolveTargetApp(requestedAppName: nil)?.name.lowercased() ?? ""
            let isTerm = frontName.contains("terminal") || frontName.contains("iterm") || frontName.contains("warp") || frontName.contains("ghostty")
            let ok = pressChord(spec, inTerminal: isTerm)
            if MacDesktopKillSwitch.shared.isStopped {
                return "Atajo detenido por el usuario (kill-switch Esc)."
            }
            return ok ? "Atajo ejecutado: \(MacDesktopSafety.adaptHotkeyForMac(spec, inTerminal: isTerm))." : "No reconocí la tecla en '\(spec)'."

        case "scroll":
            let delta = scrollDelta ?? -4
            if let px = x, let py = y {
                postSynthetic(CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: CGPoint(x: px, y: py), mouseButton: .left))
                Thread.sleep(forTimeInterval: 0.03)
            }
            if let ev = CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: Int32(delta * 3), wheel2: 0, wheel3: 0) {
                postSynthetic(ev)
            }
            return "Scroll ejecutado (delta: \(delta))."

        default:
            return "Acción desconocida '\(action)'. Usa: open_app, focus_window, press, click, double_click, right_click, type, hotkey, scroll."
        }
    }
}
#endif

// MARK: - Agent Tools (`mac_desktop_observe` & `mac_desktop_act`)

public struct MacDesktopObserveTool: AgentTool {
    public let descriptor = ToolDescriptor(
        name: "mac_desktop_observe",
        description: "Inspecciona el árbol nativo de Accesibilidad de macOS (AXUIElement) de la ventana activa o de una app específica sin capturas de pantalla. Devuelve botones, campos, menús, enlaces y sus IDs (`@e0`, `@e1`...) para operar con `mac_desktop_act`. Nunca lee contraseñas ni gestores de claves.",
        parametersJSON: #"""
        {
          "type": "object",
          "properties": {
            "app_name": { "type": "string", "description": "Opcional: nombre de la app a observar (ej. 'Safari', 'Notes', 'Calculator'). Si se omite, inspecciona la ventana externa en primer plano." },
            "max_items": { "type": "integer", "description": "Máximo de elementos interactivos a devolver (por defecto 160)." }
          }
        }
        """#,
        permissionTier: .yellowSession
    )

    public init() {}

    public func summarize(arguments: [String: Any]) -> (summary: String, preview: String?) {
        let app = (arguments["app_name"] as? String) ?? "ventana activa"
        return ("Observar UI de \(app)", nil)
    }

    public func execute(arguments: [String: Any]) async throws -> String {
        #if os(macOS)
        let appName = arguments["app_name"] as? String
        let maxItems = arguments["max_items"] as? Int ?? 160
        return await Task.detached(priority: .userInitiated) {
            MacDesktopController.shared.observe(appName: appName, maxItems: maxItems)
        }.value
        #else
        return "mac_desktop_observe solo está disponible en macOS."
        #endif
    }
}

public struct MacDesktopActTool: AgentTool {
    public let descriptor = ToolDescriptor(
        name: "mac_desktop_act",
        description: "Controla aplicaciones de macOS de forma segura (abrir apps, enfocar ventanas, pulsar elementos `@eN` por Accesibilidad, hacer clic, escribir texto Unicode, atajos de teclado o scroll). Protegido con bloqueo automático de contraseñas y kill-switch físico `Esc`.",
        parametersJSON: #"""
        {
          "type": "object",
          "properties": {
            "action": {
              "type": "string",
              "enum": ["open_app", "focus_window", "press", "click", "double_click", "right_click", "type", "hotkey", "scroll"],
              "description": "Acción a ejecutar en el escritorio de macOS."
            },
            "target": { "type": "string", "description": "Para open_app o focus_window: nombre de la app, título de ventana, ruta o URL." },
            "element_id": { "type": "string", "description": "ID del elemento observado por mac_desktop_observe (ej. '@e4') para press, click o type." },
            "text": { "type": "string", "description": "Para action='type': texto a escribir (nunca en campos de contraseña)." },
            "keys": { "type": "string", "description": "Para action='hotkey': atajo como 'cmd+l', 'enter', 'cmd+c', 'tab'." },
            "x": { "type": "number", "description": "Coordenada X opcional para click/scroll." },
            "y": { "type": "number", "description": "Coordenada Y opcional para click/scroll." },
            "scroll_delta": { "type": "integer", "description": "Para scroll: negativo baja, positivo sube (ej. -5)." }
          },
          "required": ["action"]
        }
        """#,
        permissionTier: .redExplicitApproval
    )

    public init() {}

    public func summarize(arguments: [String: Any]) -> (summary: String, preview: String?) {
        let action = (arguments["action"] as? String) ?? "act"
        let target = (arguments["target"] as? String) ?? (arguments["element_id"] as? String) ?? (arguments["keys"] as? String) ?? ""
        let detail = (arguments["text"] as? String).map { "Texto: \($0.prefix(120))" }
        return ("Mac Desktop · \(action) \(target)".trimmingCharacters(in: .whitespaces), detail)
    }

    public func execute(arguments: [String: Any]) async throws -> String {
        #if os(macOS)
        let action = (arguments["action"] as? String) ?? ""
        let target = arguments["target"] as? String
        let elementID = arguments["element_id"] as? String
        let text = arguments["text"] as? String
        let keys = arguments["keys"] as? String
        let x = (arguments["x"] as? Double) ?? (arguments["x"] as? Int).map(Double.init)
        let y = (arguments["y"] as? Double) ?? (arguments["y"] as? Int).map(Double.init)
        let scrollDelta = arguments["scroll_delta"] as? Int
        return await Task.detached(priority: .userInitiated) {
            MacDesktopController.shared.execute(
                action: action,
                target: target,
                elementID: elementID,
                text: text,
                keys: keys,
                x: x,
                y: y,
                scrollDelta: scrollDelta
            )
        }.value
        #else
        return "mac_desktop_act solo está disponible en macOS."
        #endif
    }
}
