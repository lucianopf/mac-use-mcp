import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import MacUseCore

public struct AXHandleEntry: @unchecked Sendable {
    public let element: AXUIElement
    public let raw: RawUIElement
    public let pid: pid_t
}

public enum Accessibility {
    private static let collectRoles: Set<String> = ElementFormat.interactiveRoles.union([
        "AXStaticText", "AXImage",
    ])

    private static let textRoles: Set<String> = [
        "AXTextField", "AXTextArea", "AXSearchField", "AXComboBox",
    ]

    private static let pressRoles: Set<String> = [
        "AXButton", "AXCheckBox", "AXRadioButton", "AXMenuItem", "AXMenuButton",
        "AXPopUpButton", "AXLink", "AXDisclosureTriangle", "AXTab", "AXCell", "AXRow",
    ]

    public static func isSecure(role: String, subrole: String?) -> Bool {
        role == "AXSecureTextField" || subrole == "AXSecureTextField"
    }

    private static func attr(_ el: AXUIElement, _ name: String) -> AnyObject? {
        var value: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(el, name as CFString, &value)
        return err == .success ? value : nil
    }

    private static func str(_ el: AXUIElement, _ name: String) -> String? {
        guard let s = attr(el, name) as? String, !s.isEmpty else { return nil }
        return s
    }

    public static func frame(of el: AXUIElement) -> CGRect? {
        guard let posVal = attr(el, kAXPositionAttribute),
              let sizeVal = attr(el, kAXSizeAttribute),
              CFGetTypeID(posVal) == AXValueGetTypeID(),
              CFGetTypeID(sizeVal) == AXValueGetTypeID()
        else { return nil }
        var pos = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(posVal as! AXValue, .cgPoint, &pos),
              AXValueGetValue(sizeVal as! AXValue, .cgSize, &size),
              size.width > 1, size.height > 1
        else { return nil }
        return CGRect(origin: pos, size: size)
    }

    private static func layerName(role: String, subrole: String?) -> String? {
        if role == "AXMenu" { return "menu" }
        if role == "AXPopover" { return "popover" }
        if role == "AXSheet" { return "sheet" }
        if subrole == "AXDialog" || subrole == "AXSystemDialog" { return "dialog" }
        return nil
    }

    /// Returns all unique AX windows for `pid`, falling back to `AXMainWindow` and
    /// `AXFocusedWindow` because macOS often returns an empty `AXWindows` array for apps
    /// living on another Space.
    public static func appWindows(of root: AXUIElement) -> [AXUIElement] {
        var windows = (attr(root, kAXWindowsAttribute) as? [AXUIElement]) ?? []
        func appendUnique(_ candidate: AXUIElement) {
            if !windows.contains(where: { CFEqual($0, candidate) }) {
                windows.append(candidate)
            }
        }
        if let mainWin = attr(root, kAXMainWindowAttribute), CFGetTypeID(mainWin) == AXUIElementGetTypeID() {
            appendUnique(mainWin as! AXUIElement)
        }
        if let focusedWin = attr(root, kAXFocusedWindowAttribute), CFGetTypeID(focusedWin) == AXUIElementGetTypeID() {
            appendUnique(focusedWin as! AXUIElement)
        }
        return windows
    }

    /// Returns the primary AX window frame of `pid`, useful when `CGWindowList` has no bounds.
    public static func primaryWindowBounds(pid: pid_t) -> CGRect? {
        guard AXIsProcessTrusted() else { return nil }
        let root = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(root, 0.15)
        for win in appWindows(of: root) {
            if let rect = frame(of: win), rect.width >= 50, rect.height >= 50 {
                return rect
            }
        }
        return nil
    }

    public static func focusedElement(pid: pid_t?) -> AXUIElement? {
        guard AXIsProcessTrusted() else { return nil }
        let root = pid.map { AXUIElementCreateApplication($0) } ?? AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(root, 0.1)
        guard let focused = attr(root, kAXFocusedUIElementAttribute),
              CFGetTypeID(focused) == AXUIElementGetTypeID()
        else { return nil }
        return (focused as! AXUIElement)
    }

    public static func isFocusedElementSecure(pid: pid_t?) -> Bool {
        guard let el = focusedElement(pid: pid) else { return false }
        let role = str(el, kAXRoleAttribute) ?? ""
        let subrole = str(el, kAXSubroleAttribute)
        return isSecure(role: role, subrole: subrole)
    }

    /// Reads the current text content of an element safely (never reads secure password fields).
    /// Handles both native `AXValue` and Electron/Chromium `contenteditable` fields that expose text
    /// on child `AXStaticText` nodes.
    public static func readTextValue(_ element: AXUIElement) -> String? {
        let role = str(element, kAXRoleAttribute) ?? ""
        let subrole = str(element, kAXSubroleAttribute)
        if isSecure(role: role, subrole: subrole) { return nil }

        if let raw = attr(element, kAXValueAttribute) as? String {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return raw }
        }

        // Electron/web contenteditable text areas sometimes keep text in child AXStaticText nodes.
        var parts: [String] = []
        var stack: [AXUIElement] = (attr(element, kAXChildrenAttribute) as? [AXUIElement])?.reversed() ?? []
        var seen = 0
        while let node = stack.popLast(), seen < 40 {
            seen += 1
            let r = str(node, kAXRoleAttribute) ?? ""
            let sr = str(node, kAXSubroleAttribute)
            if isSecure(role: r, subrole: sr) { continue }
            if r == "AXStaticText" {
                if let v = str(node, kAXValueAttribute) { parts.append(v) }
                else if let t = str(node, kAXTitleAttribute) { parts.append(t) }
            }
            if let kids = attr(node, kAXChildrenAttribute) as? [AXUIElement], !kids.isEmpty {
                for k in kids.reversed() { stack.append(k) }
            }
        }
        if !parts.isEmpty {
            return parts.joined(separator: "")
        }
        if let raw = attr(element, kAXValueAttribute) as? String {
            return raw
        }
        return nil
    }

    /// Walks an app's Accessibility tree and returns elements mapped into `mapping`'s image coordinates.
    public static func collect(
        pid: pid_t,
        mapping: CaptureMapping,
        limit: Int = 300,
        maxNodes: Int = 4000
    ) -> [AXHandleEntry] {
        guard AXIsProcessTrusted() else { return [] }
        let root = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(root, 0.15)

        let windows = appWindows(of: root)
        var transient: [(AXUIElement, String)] = []

        func maybeAddTransient(_ el: AXUIElement) {
            let role = str(el, kAXRoleAttribute) ?? ""
            let subrole = str(el, kAXSubroleAttribute)
            guard let layer = layerName(role: role, subrole: subrole), frame(of: el) != nil else { return }
            if transient.contains(where: { CFEqual($0.0, el) }) { return }
            transient.append((el, layer))
        }

        if let appChildren = attr(root, kAXChildrenAttribute) as? [AXUIElement] {
            appChildren.forEach(maybeAddTransient)
        }
        for w in windows {
            maybeAddTransient(w)
            if let wc = attr(w, kAXChildrenAttribute) as? [AXUIElement] {
                wc.forEach(maybeAddTransient)
            }
        }

        var stack: [(el: AXUIElement, layer: String?, isTransientRoot: Bool)] = windows.reversed().map { ($0, nil, false) }
        // Push transient layers last so LIFO pops them first.
        stack += transient.reversed().map { ($0.0, $0.1, true) }

        var results: [AXHandleEntry] = []
        var visited = 0

        while let item = stack.popLast(), visited < maxNodes, results.count < limit {
            visited += 1
            let el = item.el
            if !item.isTransientRoot, transient.contains(where: { CFEqual($0.0, el) }) { continue }

            let role = str(el, kAXRoleAttribute) ?? ""
            let subrole = str(el, kAXSubroleAttribute)
            if isSecure(role: role, subrole: subrole) { continue }

            let layer = layerName(role: role, subrole: subrole) ?? item.layer

            if collectRoles.contains(role) || subrole == "AXTabButton",
               let rectPt = frame(of: el) {
                let p0 = mapping.toImage(globalX: Double(rectPt.minX), globalY: Double(rectPt.minY))
                let p1 = mapping.toImage(globalX: Double(rectPt.maxX), globalY: Double(rectPt.maxY))
                let iw = max(1, p1.x - p0.x)
                let ih = max(1, p1.y - p0.y)
                let imgRect = RectInt(x: p0.x, y: p0.y, w: iw, h: ih)

                let title = str(el, kAXTitleAttribute)
                let desc = str(el, kAXDescriptionAttribute)
                let placeholder = str(el, "AXPlaceholderValue")
                let help = str(el, kAXHelpAttribute)
                let val = str(el, kAXValueAttribute)
                let bestName = title ?? desc ?? placeholder ?? help
                let enabled = (attr(el, kAXEnabledAttribute) as? Bool) ?? true

                let isInteractive = pressRoles.contains(role) || textRoles.contains(role) || subrole == "AXTabButton"
                if bestName != nil || val != nil || isInteractive {
                    let raw = RawUIElement(
                        role: role,
                        subrole: subrole,
                        name: bestName,
                        value: val,
                        layer: layer,
                        enabled: enabled,
                        rect: imgRect,
                        globalCenterX: Double(rectPt.midX),
                        globalCenterY: Double(rectPt.midY)
                    )
                    results.append(AXHandleEntry(element: el, raw: raw, pid: pid))
                }
            }

            if !textRoles.contains(role), let children = attr(el, kAXChildrenAttribute) as? [AXUIElement], !children.isEmpty {
                for child in children.reversed() {
                    stack.append((child, layer, false))
                }
            }
        }

        return results
    }

    /// Tries to press or select an AXUIElement directly without moving the mouse or stealing focus.
    /// Returns the action name that succeeded (e.g. "ax-press", "ax-select"), or nil if unsupported.
    public static func press(_ element: AXUIElement, subrole: String? = nil) -> String? {
        var cur: AXUIElement? = element
        for _ in 0..<5 {
            guard let el = cur else { break }
            let role = str(el, kAXRoleAttribute) ?? ""
            let sr = subrole ?? str(el, kAXSubroleAttribute)
            if isSecure(role: role, subrole: sr) { return nil }

            var actionsRef: CFArray?
            let actions = (AXUIElementCopyActionNames(el, &actionsRef) == .success ? (actionsRef as? [String]) : nil) ?? []

            if actions.contains(kAXPressAction) {
                if AXUIElementPerformAction(el, kAXPressAction as CFString) == .success {
                    return "ax-press"
                }
            }
            if sr == "AXTabButton" || role == "AXTab" || role == "AXRadioButton" {
                if AXUIElementSetAttributeValue(el, kAXSelectedAttribute as CFString, kCFBooleanTrue) == .success {
                    return "ax-select"
                }
            }
            if actions.contains(kAXConfirmAction) {
                if AXUIElementPerformAction(el, kAXConfirmAction as CFString) == .success {
                    return "ax-confirm"
                }
            }
            if let parent = attr(el, kAXParentAttribute) {
                cur = (parent as! AXUIElement)
            } else {
                break
            }
        }
        return nil
    }

    /// Attempts to focus an AXUIElement directly.
    public static func focus(_ element: AXUIElement) -> Bool {
        AXUIElementSetAttributeValue(element, kAXFocusedAttribute as CFString, kCFBooleanTrue) == .success
    }

    /// Reads whether a selectable control (tab, radio button, checkbox) is currently selected.
    /// Returns nil for non-selectable controls (like plain AXButton) so click handlers are never double-fired.
    public static func isSelected(_ element: AXUIElement) -> Bool? {
        let role = str(element, kAXRoleAttribute) ?? ""
        let subrole = str(element, kAXSubroleAttribute)
        let isSelectable = role == "AXTab" || role == "AXRadioButton" || role == "AXCheckBox" || subrole == "AXTabButton"
        guard isSelectable else { return nil }
        if let sel = attr(element, kAXSelectedAttribute) as? Bool {
            return sel
        }
        if role == "AXCheckBox" || role == "AXRadioButton" {
            if let num = attr(element, kAXValueAttribute) as? NSNumber {
                return num.intValue != 0
            }
        }
        return nil
    }

    /// Finds the AXUIElement at `(globalX, globalY)` inside `pid` (even when behind other windows)
    /// and attempts to press/select it directly without stealing focus.
    public static func pressAtPosition(pid: pid_t, globalX: Double, globalY: Double) -> String? {
        guard AXIsProcessTrusted() else { return nil }
        let root = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(root, 0.15)
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(root, Float(globalX), Float(globalY), &hit) == .success,
              let el = hit
        else { return nil }
        return press(el)
    }

    /// Attempts to write text directly to an AX text field in background mode.
    /// Does NOT claim success unless a subsequent readback confirms the value actually updated.
    public static func trySetTextValue(_ element: AXUIElement, text: String) -> Bool {
        let role = str(element, kAXRoleAttribute) ?? ""
        let subrole = str(element, kAXSubroleAttribute)
        if isSecure(role: role, subrole: subrole) { return false }
        var settable: DarwinBoolean = false
        guard AXUIElementIsAttributeSettable(element, kAXValueAttribute as CFString, &settable) == .success,
              settable.boolValue
        else { return false }
        _ = focus(element)
        return AXUIElementSetAttributeValue(element, kAXValueAttribute as CFString, text as CFTypeRef) == .success
    }
}
