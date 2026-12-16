import Foundation

public struct RectInt: Equatable, Sendable {
    public let x: Int
    public let y: Int
    public let w: Int
    public let h: Int

    public init(x: Int, y: Int, w: Int, h: Int) {
        self.x = x
        self.y = y
        self.w = w
        self.h = h
    }

    public var cx: Int { x + w / 2 }
    public var cy: Int { y + h / 2 }
}

/// Maps between captured image pixels and Quartz global screen points (top-left origin).
public struct CaptureMapping: Equatable, Sendable {
    /// Origin of the captured area in Quartz global screen points.
    public let originX: Double
    public let originY: Double
    /// Size of the captured area in Quartz global screen points.
    public let widthPt: Double
    public let heightPt: Double
    /// Size of the output JPEG image in pixels.
    public let imageW: Int
    public let imageH: Int

    public init(originX: Double, originY: Double, widthPt: Double, heightPt: Double, imageW: Int, imageH: Int) {
        self.originX = originX
        self.originY = originY
        self.widthPt = max(1, widthPt)
        self.heightPt = max(1, heightPt)
        self.imageW = max(1, imageW)
        self.imageH = max(1, imageH)
    }

    public func toImage(globalX: Double, globalY: Double) -> (x: Int, y: Int) {
        let rx = (globalX - originX) / widthPt
        let ry = (globalY - originY) / heightPt
        return (Int((rx * Double(imageW)).rounded()), Int((ry * Double(imageH)).rounded()))
    }

    public func toGlobal(imageX: Double, imageY: Double) -> (x: Double, y: Double) {
        let gx = originX + (imageX / Double(imageW)) * widthPt
        let gy = originY + (imageY / Double(imageH)) * heightPt
        return (gx, gy)
    }
}

public struct RawUIElement: Equatable, Sendable {
    public let role: String
    public let subrole: String?
    public let name: String?
    public let value: String?
    public let layer: String?
    public let enabled: Bool
    /// Bounding rectangle in captured image pixels.
    public let rect: RectInt
    /// Bounding rectangle in Quartz global screen points (for fallback clicks).
    public let globalCenterX: Double
    public let globalCenterY: Double

    public init(
        role: String,
        subrole: String? = nil,
        name: String? = nil,
        value: String? = nil,
        layer: String? = nil,
        enabled: Bool = true,
        rect: RectInt,
        globalCenterX: Double,
        globalCenterY: Double
    ) {
        self.role = role
        self.subrole = subrole
        self.name = name
        self.value = value
        self.layer = layer
        self.enabled = enabled
        self.rect = rect
        self.globalCenterX = globalCenterX
        self.globalCenterY = globalCenterY
    }
}

public struct IndexedUIElement: Equatable, Sendable {
    public let id: Int
    public let shortRole: String
    public let rawRole: String
    public let subrole: String?
    public let name: String?
    public let value: String?
    public let layer: String?
    public let enabled: Bool
    public let rect: RectInt
    public let globalCenterX: Double
    public let globalCenterY: Double
    /// Index back into the input array so the system layer can pair each ID with its AXUIElement handle.
    public let sourceIndex: Int

    public var cx: Int { rect.cx }
    public var cy: Int { rect.cy }
}

public enum ElementFormat {
    public static let interactiveRoles: Set<String> = [
        "AXButton", "AXTab", "AXRadioButton", "AXCheckBox", "AXLink",
        "AXMenuItem", "AXMenuButton", "AXPopUpButton", "AXTextField",
        "AXTextArea", "AXSearchField", "AXComboBox", "AXDisclosureTriangle",
        "AXSlider", "AXIncrementor", "AXColorWell", "AXCell", "AXRow",
    ]

    public static func shortRole(_ role: String, subrole: String? = nil) -> String {
        if subrole == "AXTabButton" { return "tab" }
        switch role {
        case "AXButton": return "button"
        case "AXRadioButton": return "radio"
        case "AXCheckBox": return "checkbox"
        case "AXTab": return "tab"
        case "AXLink": return "link"
        case "AXMenuItem": return "menu_item"
        case "AXMenuButton": return "menu_btn"
        case "AXPopUpButton": return "popup"
        case "AXTextField": return "text_field"
        case "AXTextArea": return "text_area"
        case "AXSearchField": return "search"
        case "AXComboBox": return "combobox"
        case "AXDisclosureTriangle": return "disclosure"
        case "AXSlider": return "slider"
        case "AXStaticText": return "text"
        case "AXImage": return "image"
        case "AXCell": return "cell"
        case "AXRow": return "row"
        default:
            return role.hasPrefix("AX") ? String(role.dropFirst(2)).lowercased() : role.lowercased()
        }
    }

    public static func cleanText(_ text: String?, maxLen: Int = 72) -> String? {
        guard let text else { return nil }
        let collapsed = text
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\t", with: " ")
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
        guard !collapsed.isEmpty else { return nil }
        if collapsed.count <= maxLen { return collapsed }
        return String(collapsed.prefix(maxLen - 1)) + "…"
    }

    public static func quote(_ text: String) -> String {
        let escaped = text
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return "\"\(escaped)\""
    }

    /// Prioritizes, deduplicates, filters offscreen elements, and assigns `#1..#N`.
    public static func select(
        _ raw: [RawUIElement],
        imageW: Int,
        imageH: Int,
        limit: Int = 80,
        filterText: String? = nil
    ) -> [IndexedUIElement] {
        let cap = max(1, min(limit, 250))
        let query = filterText?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        struct DedupKey: Hashable {
            let role: String
            let name: String
            let gx: Int
            let gy: Int
        }

        var seen = Set<DedupKey>()
        var scored: [(tier: Int, hasLabel: Int, order: Int, idx: Int, el: RawUIElement, name: String?, value: String?)] = []

        for (i, el) in raw.enumerated() {
            guard el.rect.w > 0, el.rect.h > 0 else { continue }
            guard el.rect.cx >= 0, el.rect.cx < imageW, el.rect.cy >= 0, el.rect.cy < imageH else { continue }

            let name = cleanText(el.name, maxLen: 72)
            let value = cleanText(el.value, maxLen: 60)

            if let query, !query.isEmpty {
                let hay = "\(shortRole(el.role, subrole: el.subrole)) \(name ?? "") \(value ?? "")".lowercased()
                if !hay.contains(query) { continue }
            }

            let key = DedupKey(
                role: el.role,
                name: String((name ?? "").prefix(48)),
                gx: el.rect.cx / 6,
                gy: el.rect.cy / 6
            )
            if !seen.insert(key).inserted { continue }

            let interactive = interactiveRoles.contains(el.role) || el.subrole == "AXTabButton"
            let inLayer = el.layer != nil
            let hasLabel = (name != nil || value != nil)

            let tier: Int
            if inLayer && interactive { tier = 0 }
            else if interactive && hasLabel { tier = 1 }
            else if interactive { tier = 2 }
            else if inLayer && hasLabel { tier = 3 }
            else { tier = 4 }

            scored.append((tier, hasLabel ? 0 : 1, i, i, el, name, value))
        }

        scored.sort {
            if $0.tier != $1.tier { return $0.tier < $1.tier }
            if $0.hasLabel != $1.hasLabel { return $0.hasLabel < $1.hasLabel }
            return $0.order < $1.order
        }

        return scored.prefix(cap).enumerated().map { offset, item in
            IndexedUIElement(
                id: offset + 1,
                shortRole: shortRole(item.el.role, subrole: item.el.subrole),
                rawRole: item.el.role,
                subrole: item.el.subrole,
                name: item.name,
                value: item.value,
                layer: item.el.layer,
                enabled: item.el.enabled,
                rect: item.el.rect,
                globalCenterX: item.el.globalCenterX,
                globalCenterY: item.el.globalCenterY,
                sourceIndex: item.idx
            )
        }
    }

    /// Ultra-compact single-line format: `#1 tab "WhatsApp" @145,53`
    public static func formatLines(_ elements: [IndexedUIElement]) -> String {
        elements.map { el in
            var s = "#\(el.id) \(el.shortRole)"
            if let name = el.name {
                s += " \(quote(name))"
            }
            if let value = el.value, value != el.name {
                s += " = \(quote(value))"
            }
            if !el.enabled {
                s += " (disabled)"
            }
            if let layer = el.layer {
                s += " [\(layer)]"
            }
            s += " @\(el.cx),\(el.cy)"
            return s
        }.joined(separator: "\n")
    }

    /// Strips emoji presentation scalars (which Electron/Slack often convert to inline images
    /// absent from `AXValue`) while keeping regular text intact.
    private static func stripEmojis(_ text: String) -> String {
        let filtered = text.unicodeScalars.filter { scalar in
            if scalar.value == 0xFE0F || scalar.value == 0x200D { return false }
            if scalar.properties.isEmojiPresentation { return false }
            return true
        }
        return String(String.UnicodeScalarView(filtered)).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Confirms whether `expected` text actually appeared in a UI text field after typing/setting.
    /// Returns false whenever `after` is unreadable or did not change to include `expected`.
    /// When `expected` mixes regular text and emojis (e.g. `"Alô! 👋"`), accepts the text portion
    /// if the app converted the emoji into an inline image outside `AXValue`.
    public static func textWasEntered(expected: String, before: String?, after: String?) -> Bool {
        let needle = expected.trimmingCharacters(in: .whitespacesAndNewlines)
        if needle.isEmpty { return true }
        guard let after else { return false }
        let afterTrim = after.trimmingCharacters(in: .whitespacesAndNewlines)
        let beforeTrim = (before ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

        func matches(_ target: String) -> Bool {
            guard !target.isEmpty, afterTrim.contains(target) else { return false }
            if beforeTrim.contains(target) {
                return afterTrim.count >= beforeTrim.count + target.count
            }
            return afterTrim != beforeTrim
        }

        if matches(needle) { return true }
        let plain = stripEmojis(needle)
        if !plain.isEmpty && plain != needle {
            return matches(plain)
        }
        return false
    }

    /// Finds the best matching element for a text `target` and optional `role` filter.
    /// Ranking: exact name > prefix name > substring name > substring value; enabled and interactive preferred.
    public static func findMatch(
        in elements: [IndexedUIElement],
        target: String,
        role: String? = nil,
        enabledOnly: Bool = false
    ) -> IndexedUIElement? {
        let needle = target.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else { return nil }
        let roleNeedle = role?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        var best: (score: (Int, Int, Int, Int, Int), el: IndexedUIElement)? = nil
        for (idx, el) in elements.enumerated() {
            if enabledOnly && !el.enabled { continue }
            if let roleNeedle, !roleNeedle.isEmpty {
                let sRole = el.shortRole.lowercased()
                let rRole = el.rawRole.lowercased()
                if sRole != roleNeedle && rRole != roleNeedle && !sRole.contains(roleNeedle) {
                    continue
                }
            }
            let name = (el.name ?? "").lowercased()
            let val = (el.value ?? "").lowercased()
            let matchRank: Int
            if name == needle { matchRank = 0 }
            else if name.hasPrefix(needle) { matchRank = 1 }
            else if name.contains(needle) { matchRank = 2 }
            else if val.contains(needle) { matchRank = 3 }
            else { continue }

            let score = (
                matchRank,
                el.enabled ? 0 : 1,
                el.layer != nil ? 0 : 1,
                interactiveRoles.contains(el.rawRole) || el.subrole == "AXTabButton" ? 0 : 1,
                idx
            )
            if best == nil || score < best!.score {
                best = (score, el)
            }
        }
        return best?.el
    }
}
