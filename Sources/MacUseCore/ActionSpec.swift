import Foundation

public enum MouseButton: String, Equatable, Sendable {
    case left, right, middle
}

public enum ClickMethod: String, Equatable, Sendable {
    case auto, ax, pid, peek
}

public enum ActionStep: Equatable, Sendable {
    case click(elementID: Int?, target: String? = nil, role: String? = nil, x: Double?, y: Double?, button: MouseButton, count: Int, method: ClickMethod = .auto)
    case move(elementID: Int?, target: String? = nil, role: String? = nil, x: Double?, y: Double?)
    case drag(x1: Double, y1: Double, x2: Double, y2: Double)
    case scroll(elementID: Int?, target: String? = nil, role: String? = nil, x: Double?, y: Double?, dx: Int, dy: Int)
    case type(text: String, elementID: Int?, target: String? = nil, role: String? = nil, submit: Bool)
    case hotkey(combo: KeyCombo, raw: String)
    case focusApp(name: String)
    case openURL(url: String)
    case wait(ms: Int)
    case waitFor(target: String, role: String? = nil, timeoutMS: Int = 2500, enabledOnly: Bool = true)

    public static func parse(_ value: JSONValue) throws -> ActionStep {
        guard case .object(let obj) = value, let rawType = obj["action"]?.stringValue?.lowercased() else {
            throw NSError(domain: "ActionSpec", code: 1, userInfo: [NSLocalizedDescriptionKey: "Each action requires an 'action' string"])
        }

        let elID = obj["element_id"]?.intValue ?? obj["id"]?.intValue
        let target = obj["target"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanTarget = (target?.isEmpty == false) ? target : nil
        let role = obj["role"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanRole = (role?.isEmpty == false) ? role : nil
        let x = obj["x"]?.doubleValue
        let y = obj["y"]?.doubleValue
        let clickMethod = ClickMethod(rawValue: obj["method"]?.stringValue?.lowercased() ?? "auto") ?? .auto

        switch rawType {
        case "click", "press":
            guard elID != nil || cleanTarget != nil || (x != nil && y != nil) else {
                throw NSError(domain: "ActionSpec", code: 2, userInfo: [NSLocalizedDescriptionKey: "click requires element_id, target, or x and y"])
            }
            let btn = MouseButton(rawValue: obj["button"]?.stringValue?.lowercased() ?? "left") ?? .left
            let count = max(1, min(obj["count"]?.intValue ?? 1, 3))
            return .click(elementID: elID, target: cleanTarget, role: cleanRole, x: x, y: y, button: btn, count: count, method: clickMethod)

        case "double_click", "doubleclick", "double":
            guard elID != nil || cleanTarget != nil || (x != nil && y != nil) else {
                throw NSError(domain: "ActionSpec", code: 3, userInfo: [NSLocalizedDescriptionKey: "double_click requires element_id, target, or x and y"])
            }
            return .click(elementID: elID, target: cleanTarget, role: cleanRole, x: x, y: y, button: .left, count: 2, method: clickMethod)

        case "right_click", "rightclick":
            guard elID != nil || cleanTarget != nil || (x != nil && y != nil) else {
                throw NSError(domain: "ActionSpec", code: 4, userInfo: [NSLocalizedDescriptionKey: "right_click requires element_id, target, or x and y"])
            }
            return .click(elementID: elID, target: cleanTarget, role: cleanRole, x: x, y: y, button: .right, count: 1, method: clickMethod)

        case "move", "hover":
            guard elID != nil || cleanTarget != nil || (x != nil && y != nil) else {
                throw NSError(domain: "ActionSpec", code: 5, userInfo: [NSLocalizedDescriptionKey: "move requires element_id, target, or x and y"])
            }
            return .move(elementID: elID, target: cleanTarget, role: cleanRole, x: x, y: y)

        case "drag":
            guard let x1 = obj["x1"]?.doubleValue, let y1 = obj["y1"]?.doubleValue,
                  let x2 = obj["x2"]?.doubleValue, let y2 = obj["y2"]?.doubleValue else {
                throw NSError(domain: "ActionSpec", code: 6, userInfo: [NSLocalizedDescriptionKey: "drag requires x1, y1, x2, y2"])
            }
            return .drag(x1: x1, y1: y1, x2: x2, y2: y2)

        case "scroll":
            let dx = obj["dx"]?.intValue ?? 0
            let dy = obj["dy"]?.intValue ?? -300
            return .scroll(elementID: elID, target: cleanTarget, role: cleanRole, x: x, y: y, dx: dx, dy: dy)

        case "type", "write":
            guard let text = obj["text"]?.stringValue else {
                throw NSError(domain: "ActionSpec", code: 7, userInfo: [NSLocalizedDescriptionKey: "type requires text"])
            }
            let submit = obj["submit"]?.boolValue ?? false
            return .type(text: text, elementID: elID, target: cleanTarget, role: cleanRole, submit: submit)

        case "hotkey", "key":
            guard let keys = obj["keys"]?.stringValue ?? obj["key"]?.stringValue else {
                throw NSError(domain: "ActionSpec", code: 8, userInfo: [NSLocalizedDescriptionKey: "hotkey requires keys (e.g. 'cmd+l', 'return')"])
            }
            let combo = try KeyMap.parse(keys)
            return .hotkey(combo: combo, raw: keys)

        case "focus_app", "focus", "open_app":
            guard let app = obj["app"]?.stringValue ?? obj["name"]?.stringValue, !app.trimmingCharacters(in: .whitespaces).isEmpty else {
                throw NSError(domain: "ActionSpec", code: 9, userInfo: [NSLocalizedDescriptionKey: "focus_app requires app"])
            }
            return .focusApp(name: app)

        case "open_url":
            guard let url = obj["url"]?.stringValue, !url.trimmingCharacters(in: .whitespaces).isEmpty else {
                throw NSError(domain: "ActionSpec", code: 10, userInfo: [NSLocalizedDescriptionKey: "open_url requires url"])
            }
            return .openURL(url: url)

        case "wait", "sleep":
            let ms = max(0, min(obj["ms"]?.intValue ?? 300, 10_000))
            return .wait(ms: ms)

        case "wait_for", "waitfor":
            guard let cleanTarget else {
                throw NSError(domain: "ActionSpec", code: 12, userInfo: [NSLocalizedDescriptionKey: "wait_for requires target text"])
            }
            let timeout = max(100, min(obj["timeout_ms"]?.intValue ?? 2500, 15_000))
            let enabledOnly = obj["enabled_only"]?.boolValue ?? true
            return .waitFor(target: cleanTarget, role: cleanRole, timeoutMS: timeout, enabledOnly: enabledOnly)

        default:
            throw NSError(domain: "ActionSpec", code: 11, userInfo: [NSLocalizedDescriptionKey: "Unknown action: \(rawType)"])
        }
    }
}
