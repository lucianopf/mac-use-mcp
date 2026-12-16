import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import MacUseCore

public enum InputExecutor {
    public static func postMouseClick(at point: CGPoint, button: MouseButton = .left, count: Int = 1) throws {
        guard AXIsProcessTrusted() else {
            throw NSError(
                domain: "InputExecutor",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Accessibility permission is required to post mouse events."]
            )
        }
        guard let src = CGEventSource(stateID: .hidSystemState) else {
            throw NSError(domain: "InputExecutor", code: 2, userInfo: [NSLocalizedDescriptionKey: "Failed to create CGEventSource"])
        }

        let (downType, upType, cgBtn): (CGEventType, CGEventType, CGMouseButton) = switch button {
        case .left: (.leftMouseDown, .leftMouseUp, .left)
        case .right: (.rightMouseDown, .rightMouseUp, .right)
        case .middle: (.otherMouseDown, .otherMouseUp, .center)
        }

        // Move cursor first so hover states and active window routing work reliably.
        if let move = CGEvent(mouseEventSource: src, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: cgBtn) {
            move.post(tap: .cghidEventTap)
            usleep(15_000)
        }

        for i in 1...max(1, count) {
            guard let down = CGEvent(mouseEventSource: src, mouseType: downType, mouseCursorPosition: point, mouseButton: cgBtn),
                  let up = CGEvent(mouseEventSource: src, mouseType: upType, mouseCursorPosition: point, mouseButton: cgBtn)
            else { continue }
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
        guard let src = CGEventSource(stateID: .hidSystemState) else { return }
        let (downType, upType, cgBtn): (CGEventType, CGEventType, CGMouseButton) = switch button {
        case .left: (.leftMouseDown, .leftMouseUp, .left)
        case .right: (.rightMouseDown, .rightMouseUp, .right)
        case .middle: (.otherMouseDown, .otherMouseUp, .center)
        }
        for i in 1...max(1, count) {
            guard let down = CGEvent(mouseEventSource: src, mouseType: downType, mouseCursorPosition: point, mouseButton: cgBtn),
                  let up = CGEvent(mouseEventSource: src, mouseType: upType, mouseCursorPosition: point, mouseButton: cgBtn)
            else { continue }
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
        guard let src = CGEventSource(stateID: .hidSystemState),
              let ev = CGEvent(mouseEventSource: src, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: .left)
        else { return }
        ev.post(tap: .cghidEventTap)
    }

    public static func postDrag(from start: CGPoint, to end: CGPoint) throws {
        guard AXIsProcessTrusted() else {
            throw NSError(domain: "InputExecutor", code: 1, userInfo: [NSLocalizedDescriptionKey: "Accessibility permission is required."])
        }
        guard let src = CGEventSource(stateID: .hidSystemState) else { return }
        CGEvent(mouseEventSource: src, mouseType: .mouseMoved, mouseCursorPosition: start, mouseButton: .left)?.post(tap: .cghidEventTap)
        usleep(20_000)
        CGEvent(mouseEventSource: src, mouseType: .leftMouseDown, mouseCursorPosition: start, mouseButton: .left)?.post(tap: .cghidEventTap)
        usleep(30_000)

        let steps = 12
        for i in 1...steps {
            let t = CGFloat(i) / CGFloat(steps)
            let p = CGPoint(x: start.x + (end.x - start.x) * t, y: start.y + (end.y - start.y) * t)
            CGEvent(mouseEventSource: src, mouseType: .leftMouseDragged, mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap)
            usleep(12_000)
        }
        CGEvent(mouseEventSource: src, mouseType: .leftMouseUp, mouseCursorPosition: end, mouseButton: .left)?.post(tap: .cghidEventTap)
    }

    public static func postScroll(at point: CGPoint?, dx: Int, dy: Int) throws {
        guard AXIsProcessTrusted() else {
            throw NSError(domain: "InputExecutor", code: 1, userInfo: [NSLocalizedDescriptionKey: "Accessibility permission is required."])
        }
        guard let src = CGEventSource(stateID: .hidSystemState) else { return }
        if let point {
            CGEvent(mouseEventSource: src, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: .left)?.post(tap: .cghidEventTap)
            usleep(15_000)
        }
        if let ev = CGEvent(scrollWheelEvent2Source: src, units: .pixel, wheelCount: 2, wheel1: Int32(dy), wheel2: Int32(dx), wheel3: 0) {
            ev.post(tap: .cghidEventTap)
        }
    }

    public static func postScrollToPID(_ pid: pid_t, at point: CGPoint?, dx: Int, dy: Int) throws {
        guard AXIsProcessTrusted() else {
            throw NSError(domain: "InputExecutor", code: 1, userInfo: [NSLocalizedDescriptionKey: "Accessibility permission is required."])
        }
        guard let src = CGEventSource(stateID: .hidSystemState) else { return }
        if let ev = CGEvent(scrollWheelEvent2Source: src, units: .pixel, wheelCount: 2, wheel1: Int32(dy), wheel2: Int32(dx), wheel3: 0) {
            if let point { ev.location = point }
            ev.postToPid(pid)
        }
    }

    public static func postHotkey(_ combo: KeyCombo) throws {
        guard AXIsProcessTrusted() else {
            throw NSError(domain: "InputExecutor", code: 1, userInfo: [NSLocalizedDescriptionKey: "Accessibility permission is required."])
        }
        guard let src = CGEventSource(stateID: .hidSystemState) else { return }
        var flags: CGEventFlags = []
        if combo.modifiers.contains(.command) { flags.insert(.maskCommand) }
        if combo.modifiers.contains(.shift) { flags.insert(.maskShift) }
        if combo.modifiers.contains(.option) { flags.insert(.maskAlternate) }
        if combo.modifiers.contains(.control) { flags.insert(.maskControl) }

        guard let down = CGEvent(keyboardEventSource: src, virtualKey: combo.keyCode, keyDown: true),
              let up = CGEvent(keyboardEventSource: src, virtualKey: combo.keyCode, keyDown: false)
        else { return }
        down.flags = flags
        up.flags = flags
        down.post(tap: .cghidEventTap)
        usleep(20_000)
        up.post(tap: .cghidEventTap)
    }

    public static func postHotkeyToPID(_ pid: pid_t, combo: KeyCombo) throws {
        guard AXIsProcessTrusted() else {
            throw NSError(domain: "InputExecutor", code: 1, userInfo: [NSLocalizedDescriptionKey: "Accessibility permission is required."])
        }
        guard let src = CGEventSource(stateID: .hidSystemState) else { return }
        var flags: CGEventFlags = []
        if combo.modifiers.contains(.command) { flags.insert(.maskCommand) }
        if combo.modifiers.contains(.shift) { flags.insert(.maskShift) }
        if combo.modifiers.contains(.option) { flags.insert(.maskAlternate) }
        if combo.modifiers.contains(.control) { flags.insert(.maskControl) }
        guard let down = CGEvent(keyboardEventSource: src, virtualKey: combo.keyCode, keyDown: true),
              let up = CGEvent(keyboardEventSource: src, virtualKey: combo.keyCode, keyDown: false)
        else { return }
        down.flags = flags
        up.flags = flags
        down.postToPid(pid)
        usleep(20_000)
        up.postToPid(pid)
    }

    /// Posts Unicode text directly to `pid` in background mode without stealing foreground focus.
    public static func postUnicodeTextToPID(_ pid: pid_t, text: String) throws {
        guard AXIsProcessTrusted() else {
            throw NSError(domain: "InputExecutor", code: 1, userInfo: [NSLocalizedDescriptionKey: "Accessibility permission is required."])
        }
        if Accessibility.isFocusedElementSecure(pid: pid) {
            throw NSError(
                domain: "InputExecutor",
                code: 3,
                userInfo: [NSLocalizedDescriptionKey: "Refused to type into a password/secure text field."]
            )
        }
        guard let src = CGEventSource(stateID: .hidSystemState) else { return }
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
                        down.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: &chunk)
                        up.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: &chunk)
                        down.postToPid(pid)
                        usleep(8_000)
                        up.postToPid(pid)
                        usleep(8_000)
                    }
                    offset = end
                }
            }
            if idx < segments.count - 1 {
                try postHotkeyToPID(pid, combo: KeyCombo(keyCode: 0x24))
                usleep(15_000)
            }
        }
    }

    /// Posts Unicode text reliably (including accented characters like ç, ã, é).
    public static func postUnicodeText(_ text: String) throws {
        guard AXIsProcessTrusted() else {
            throw NSError(domain: "InputExecutor", code: 1, userInfo: [NSLocalizedDescriptionKey: "Accessibility permission is required."])
        }
        if Accessibility.isFocusedElementSecure(pid: Windows.frontmostApp?.processIdentifier) {
            throw NSError(
                domain: "InputExecutor",
                code: 3,
                userInfo: [NSLocalizedDescriptionKey: "Refused to type into a password/secure text field."]
            )
        }
        guard let src = CGEventSource(stateID: .hidSystemState) else { return }

        // Split on newlines so Return key is posted properly for multiline input.
        let segments = text.split(separator: "\n", omittingEmptySubsequences: false)
        for (idx, seg) in segments.enumerated() {
            if !seg.isEmpty {
                let utf16 = Array(seg.utf16)
                // Chunk in blocks of 20 UTF-16 code units for CGEvent stability.
                var offset = 0
                while offset < utf16.count {
                    let end = min(offset + 20, utf16.count)
                    var chunk = Array(utf16[offset..<end])
                    if let down = CGEvent(keyboardEventSource: src, virtualKey: 0, keyDown: true),
                       let up = CGEvent(keyboardEventSource: src, virtualKey: 0, keyDown: false) {
                        down.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: &chunk)
                        up.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: &chunk)
                        down.post(tap: .cghidEventTap)
                        usleep(8_000)
                        up.post(tap: .cghidEventTap)
                        usleep(8_000)
                    }
                    offset = end
                }
            }
            if idx < segments.count - 1 {
                try postHotkey(KeyCombo(keyCode: 0x24)) // Return
                usleep(15_000)
            }
        }
    }
}
