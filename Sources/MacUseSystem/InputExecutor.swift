import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import MacUseCore

public enum InputExecutor {
    /// Isolated private event source so synthesized modifier keys never contaminate or latch
    /// into the system's physical HID modifier state (`hidSystemState`).
    private static func makeSource() throws -> CGEventSource {
        guard let src = CGEventSource(stateID: .privateState) else {
            throw NSError(domain: "InputExecutor", code: 2, userInfo: [NSLocalizedDescriptionKey: "Failed to create CGEventSource"])
        }
        return src
    }

    private static func modifierKeyCodes(for modifiers: KeyModifiers) -> [(CGKeyCode, CGEventFlags)] {
        var list: [(CGKeyCode, CGEventFlags)] = []
        if modifiers.contains(.command) { list.append((0x37, .maskCommand)) }
        if modifiers.contains(.shift) { list.append((0x38, .maskShift)) }
        if modifiers.contains(.option) { list.append((0x3A, .maskAlternate)) }
        if modifiers.contains(.control) { list.append((0x3B, .maskControl)) }
        return list
    }

    private static func cgFlags(for modifiers: KeyModifiers) -> CGEventFlags {
        var flags: CGEventFlags = []
        if modifiers.contains(.command) { flags.insert(.maskCommand) }
        if modifiers.contains(.shift) { flags.insert(.maskShift) }
        if modifiers.contains(.option) { flags.insert(.maskAlternate) }
        if modifiers.contains(.control) { flags.insert(.maskControl) }
        return flags
    }

    /// Current physical cursor position in Quartz global coordinates.
    public static func currentMouseLocation() -> CGPoint? {
        CGEvent(source: nil)?.location
    }

    /// Waits briefly if the user is actively holding a physical mouse button (e.g. dragging/selecting)
    /// so a peek action never interrupts their gesture.
    public static func waitUntilMouseReleased(maxWaitMS: Int = 1500) {
        let deadline = Date().addingTimeInterval(Double(maxWaitMS) / 1000.0)
        while Date() < deadline {
            let left = CGEventSource.buttonState(.hidSystemState, button: .left)
            let right = CGEventSource.buttonState(.hidSystemState, button: .right)
            if !left && !right { return }
            usleep(25_000)
        }
    }

    /// Restores the physical cursor back to `savedPoint` quietly without generating click events.
    public static func restoreMouseLocation(_ savedPoint: CGPoint?) {
        guard let savedPoint else { return }
        CGWarpMouseCursorPosition(savedPoint)
        // Re-associate cursor so physical mouse movement remains seamless immediately after warp.
        CGAssociateMouseAndMouseCursorPosition(boolean_t(1))
    }

    /// Fast "peek click": waits if the user is clicking/dragging, saves physical mouse + frontmost app,
    /// performs a real click at `point` (optionally focusing `targetApp` first when occluded),
    /// and immediately restores both cursor position and previous frontmost app.
    public static func peekClick(
        at point: CGPoint,
        targetApp: NSRunningApplication?,
        needsFocus: Bool,
        button: MouseButton = .left,
        count: Int = 1
    ) async throws {
        waitUntilMouseReleased()
        let savedMouse = currentMouseLocation()
        let savedFront = Windows.frontmostApp

        if needsFocus, let targetApp, savedFront?.processIdentifier != targetApp.processIdentifier {
            await MainActor.run {
                targetApp.unhide()
                targetApp.activate(options: [.activateAllWindows])
            }
            try? await Task.sleep(nanoseconds: 70_000_000)
        }

        defer {
            restoreMouseLocation(savedMouse)
            if let savedFront, let targetApp, savedFront.processIdentifier != targetApp.processIdentifier {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) {
                    savedFront.activate(options: [])
                }
            }
        }

        try postMouseClick(at: point, button: button, count: count)
        try? await Task.sleep(nanoseconds: 30_000_000)
    }

    /// Fast "peek type": saves mouse + frontmost app, briefly focuses target app to click & type
    /// into web/Electron/canvas fields that ignore background keyboard events, and restores focus + cursor.
    public static func peekType(
        at point: CGPoint?,
        targetApp: NSRunningApplication?,
        text: String,
        submit: Bool
    ) async throws {
        waitUntilMouseReleased()
        let savedMouse = currentMouseLocation()
        let savedFront = Windows.frontmostApp

        if let targetApp, savedFront?.processIdentifier != targetApp.processIdentifier {
            await MainActor.run {
                targetApp.unhide()
                targetApp.activate(options: [.activateAllWindows])
            }
            try? await Task.sleep(nanoseconds: 80_000_000)
        }

        defer {
            restoreMouseLocation(savedMouse)
            if let savedFront, let targetApp, savedFront.processIdentifier != targetApp.processIdentifier {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                    savedFront.activate(options: [])
                }
            }
        }

        if let point {
            try postMouseClick(at: point, button: .left, count: 1)
            try? await Task.sleep(nanoseconds: 60_000_000)
        }
        try postUnicodeText(text)
        if submit {
            try? await Task.sleep(nanoseconds: 50_000_000)
            try postHotkey(KeyCombo(keyCode: 0x24))
        }
        try? await Task.sleep(nanoseconds: 40_000_000)
    }

    public static func postMouseClick(at point: CGPoint, button: MouseButton = .left, count: Int = 1) throws {
        guard AXIsProcessTrusted() else {
            throw NSError(
                domain: "InputExecutor",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Accessibility permission is required to post mouse events."]
            )
        }
        let src = try makeSource()

        let (downType, upType, cgBtn): (CGEventType, CGEventType, CGMouseButton) = switch button {
        case .left: (.leftMouseDown, .leftMouseUp, .left)
        case .right: (.rightMouseDown, .rightMouseUp, .right)
        case .middle: (.otherMouseDown, .otherMouseUp, .center)
        }

        if let move = CGEvent(mouseEventSource: src, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: cgBtn) {
            move.flags = []
            move.post(tap: .cghidEventTap)
            usleep(15_000)
        }

        for i in 1...max(1, count) {
            guard let down = CGEvent(mouseEventSource: src, mouseType: downType, mouseCursorPosition: point, mouseButton: cgBtn),
                  let up = CGEvent(mouseEventSource: src, mouseType: upType, mouseCursorPosition: point, mouseButton: cgBtn)
            else { continue }
            down.flags = []
            up.flags = []
            down.setIntegerValueField(.mouseEventClickState, value: Int64(i))
            up.setIntegerValueField(.mouseEventClickState, value: Int64(i))
            down.post(tap: .cghidEventTap)
            usleep(18_000)
            up.post(tap: .cghidEventTap)
            if i < count { usleep(35_000) }
        }
    }

    /// Background mouse click sent directly to `pid` without moving the user's real cursor or stealing focus.
    public static func postMouseClickToPID(_ pid: pid_t, at point: CGPoint, button: MouseButton = .left, count: Int = 1) throws {
        guard AXIsProcessTrusted() else {
            throw NSError(domain: "InputExecutor", code: 1, userInfo: [NSLocalizedDescriptionKey: "Accessibility permission is required."])
        }
        let src = try makeSource()
        let (downType, upType, cgBtn): (CGEventType, CGEventType, CGMouseButton) = switch button {
        case .left: (.leftMouseDown, .leftMouseUp, .left)
        case .right: (.rightMouseDown, .rightMouseUp, .right)
        case .middle: (.otherMouseDown, .otherMouseUp, .center)
        }
        for i in 1...max(1, count) {
            guard let down = CGEvent(mouseEventSource: src, mouseType: downType, mouseCursorPosition: point, mouseButton: cgBtn),
                  let up = CGEvent(mouseEventSource: src, mouseType: upType, mouseCursorPosition: point, mouseButton: cgBtn)
            else { continue }
            down.flags = []
            up.flags = []
            down.setIntegerValueField(.mouseEventClickState, value: Int64(i))
            up.setIntegerValueField(.mouseEventClickState, value: Int64(i))
            down.postToPid(pid)
            usleep(18_000)
            up.postToPid(pid)
            if i < count { usleep(35_000) }
        }
    }

    public static func postMouseMove(to point: CGPoint) throws {
        guard AXIsProcessTrusted() else {
            throw NSError(domain: "InputExecutor", code: 1, userInfo: [NSLocalizedDescriptionKey: "Accessibility permission is required."])
        }
        let src = try makeSource()
        guard let ev = CGEvent(mouseEventSource: src, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: .left)
        else { return }
        ev.flags = []
        ev.post(tap: .cghidEventTap)
    }

    public static func postDrag(from start: CGPoint, to end: CGPoint) throws {
        guard AXIsProcessTrusted() else {
            throw NSError(domain: "InputExecutor", code: 1, userInfo: [NSLocalizedDescriptionKey: "Accessibility permission is required."])
        }
        let src = try makeSource()
        if let m = CGEvent(mouseEventSource: src, mouseType: .mouseMoved, mouseCursorPosition: start, mouseButton: .left) {
            m.flags = []
            m.post(tap: .cghidEventTap)
        }
        usleep(20_000)
        if let d = CGEvent(mouseEventSource: src, mouseType: .leftMouseDown, mouseCursorPosition: start, mouseButton: .left) {
            d.flags = []
            d.post(tap: .cghidEventTap)
        }
        usleep(30_000)

        let steps = 12
        for i in 1...steps {
            let t = CGFloat(i) / CGFloat(steps)
            let p = CGPoint(x: start.x + (end.x - start.x) * t, y: start.y + (end.y - start.y) * t)
            if let ev = CGEvent(mouseEventSource: src, mouseType: .leftMouseDragged, mouseCursorPosition: p, mouseButton: .left) {
                ev.flags = []
                ev.post(tap: .cghidEventTap)
            }
            usleep(12_000)
        }
        if let u = CGEvent(mouseEventSource: src, mouseType: .leftMouseUp, mouseCursorPosition: end, mouseButton: .left) {
            u.flags = []
            u.post(tap: .cghidEventTap)
        }
    }

    public static func postScroll(at point: CGPoint?, dx: Int, dy: Int) throws {
        guard AXIsProcessTrusted() else {
            throw NSError(domain: "InputExecutor", code: 1, userInfo: [NSLocalizedDescriptionKey: "Accessibility permission is required."])
        }
        let src = try makeSource()
        if let point, let move = CGEvent(mouseEventSource: src, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: .left) {
            move.flags = []
            move.post(tap: .cghidEventTap)
            usleep(15_000)
        }
        if let ev = CGEvent(scrollWheelEvent2Source: src, units: .pixel, wheelCount: 2, wheel1: Int32(dy), wheel2: Int32(dx), wheel3: 0) {
            ev.flags = []
            ev.post(tap: .cghidEventTap)
        }
    }

    public static func postScrollToPID(_ pid: pid_t, at point: CGPoint?, dx: Int, dy: Int) throws {
        guard AXIsProcessTrusted() else {
            throw NSError(domain: "InputExecutor", code: 1, userInfo: [NSLocalizedDescriptionKey: "Accessibility permission is required."])
        }
        let src = try makeSource()
        if let ev = CGEvent(scrollWheelEvent2Source: src, units: .pixel, wheelCount: 2, wheel1: Int32(dy), wheel2: Int32(dx), wheel3: 0) {
            ev.flags = []
            if let point { ev.location = point }
            ev.postToPid(pid)
        }
    }

    /// Posts a hotkey cleanly and explicitly releases all modifier keys afterward so
    /// Cmd/Shift/Option/Control can never get stuck in HID or session state.
    public static func postHotkey(_ combo: KeyCombo) throws {
        try postHotkeyInternal(combo, targetPID: nil)
    }

    public static func postHotkeyToPID(_ pid: pid_t, combo: KeyCombo) throws {
        try postHotkeyInternal(combo, targetPID: pid)
    }

    private static func postHotkeyInternal(_ combo: KeyCombo, targetPID: pid_t?) throws {
        guard AXIsProcessTrusted() else {
            throw NSError(domain: "InputExecutor", code: 1, userInfo: [NSLocalizedDescriptionKey: "Accessibility permission is required."])
        }
        let src = try makeSource()
        let mods = modifierKeyCodes(for: combo.modifiers)
        let allFlags = cgFlags(for: combo.modifiers)

        func send(_ event: CGEvent) {
            if let pid = targetPID {
                event.postToPid(pid)
            } else {
                event.post(tap: .cghidEventTap)
            }
        }

        // Only emit standalone flagsChanged modifier events for global (foreground) hotkeys.
        // Posting modifier flagsChanged directly to a background PID can trigger menu-bar/app activation;
        // attaching `allFlags` to the keyDown event itself is sufficient for PID-targeted events.
        var activeFlags: CGEventFlags = []
        if targetPID == nil {
            for (modCode, modFlag) in mods {
                activeFlags.insert(modFlag)
                if let ev = CGEvent(keyboardEventSource: src, virtualKey: modCode, keyDown: true) {
                    ev.type = .flagsChanged
                    ev.flags = activeFlags
                    send(ev)
                    usleep(8_000)
                }
            }
        }

        defer {
            if targetPID == nil {
                var remaining = activeFlags
                for (modCode, modFlag) in mods.reversed() {
                    remaining.remove(modFlag)
                    if let ev = CGEvent(keyboardEventSource: src, virtualKey: modCode, keyDown: false) {
                        ev.type = .flagsChanged
                        ev.flags = remaining
                        send(ev)
                        usleep(8_000)
                    }
                }
            }
        }

        guard let down = CGEvent(keyboardEventSource: src, virtualKey: combo.keyCode, keyDown: true),
              let up = CGEvent(keyboardEventSource: src, virtualKey: combo.keyCode, keyDown: false)
        else { return }
        down.flags = allFlags
        up.flags = []

        // Electron/Chromium contenteditable fields expect the Unicode character on Return/Tab
        // events posted to a background PID; otherwise the virtual keycode alone may be ignored.
        if combo.modifiers.isEmpty {
            if combo.keyCode == 0x24 { // Return
                var cr: UniChar = 0x000D
                down.keyboardSetUnicodeString(stringLength: 1, unicodeString: &cr)
                up.keyboardSetUnicodeString(stringLength: 1, unicodeString: &cr)
            } else if combo.keyCode == 0x30 { // Tab
                var tab: UniChar = 0x0009
                down.keyboardSetUnicodeString(stringLength: 1, unicodeString: &tab)
                up.keyboardSetUnicodeString(stringLength: 1, unicodeString: &tab)
            }
        }

        send(down)
        usleep(20_000)
        send(up)
        usleep(12_000)
    }

    /// Posts Unicode text reliably (including accented characters like ç, ã, é) with explicit empty flags.
    public static func postUnicodeText(_ text: String) throws {
        try postUnicodeTextInternal(text, targetPID: nil)
    }

    /// Posts Unicode text directly to `pid` in background mode with explicit empty flags.
    public static func postUnicodeTextToPID(_ pid: pid_t, text: String) throws {
        try postUnicodeTextInternal(text, targetPID: pid)
    }

    private static func postUnicodeTextInternal(_ text: String, targetPID: pid_t?) throws {
        guard AXIsProcessTrusted() else {
            throw NSError(domain: "InputExecutor", code: 1, userInfo: [NSLocalizedDescriptionKey: "Accessibility permission is required."])
        }
        let checkPID = targetPID ?? Windows.frontmostApp?.processIdentifier
        if Accessibility.isFocusedElementSecure(pid: checkPID) {
            throw NSError(
                domain: "InputExecutor",
                code: 3,
                userInfo: [NSLocalizedDescriptionKey: "Refused to type into a password/secure text field."]
            )
        }
        let src = try makeSource()

        func send(_ event: CGEvent) {
            if let pid = targetPID {
                event.postToPid(pid)
            } else {
                event.post(tap: .cghidEventTap)
            }
        }

        let segments = text.split(separator: "\n", omittingEmptySubsequences: false)
        for (idx, seg) in segments.enumerated() {
            if !seg.isEmpty {
                let utf16 = Array(seg.utf16)
                var offset = 0
                while offset < utf16.count {
                    let end = min(offset + 20, utf16.count)
                    var chunk = Array(utf16[offset..<end])
                    if let down = CGEvent(keyboardEventSource: src, virtualKey: 0, keyDown: true),
                       let up = CGEvent(keyboardEventSource: src, virtualKey: 0, keyDown: false) {
                        down.flags = []
                        up.flags = []
                        down.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: &chunk)
                        up.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: &chunk)
                        send(down)
                        usleep(8_000)
                        send(up)
                        usleep(8_000)
                    }
                    offset = end
                }
            }
            if idx < segments.count - 1 {
                try postHotkeyInternal(KeyCombo(keyCode: 0x24), targetPID: targetPID)
                usleep(15_000)
            }
        }
    }
}
