import Foundation

public struct KeyModifiers: OptionSet, Equatable, Sendable {
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }

    public static let command = KeyModifiers(rawValue: 1 << 0)
    public static let shift = KeyModifiers(rawValue: 1 << 1)
    public static let option = KeyModifiers(rawValue: 1 << 2)
    public static let control = KeyModifiers(rawValue: 1 << 3)
}

public struct KeyCombo: Equatable, Sendable {
    public let keyCode: UInt16
    public let modifiers: KeyModifiers

    public init(keyCode: UInt16, modifiers: KeyModifiers = []) {
        self.keyCode = keyCode
        self.modifiers = modifiers
    }
}

/// Maps human-friendly hotkey strings like "cmd+l", "ctrl+shift+tab", "return", "esc"
/// to macOS virtual keycodes (ANSI US layout).
public enum KeyMap {
    public static let keyCodes: [String: UInt16] = [
        // Letters
        "a": 0x00, "s": 0x01, "d": 0x02, "f": 0x03, "h": 0x04, "g": 0x05,
        "z": 0x06, "x": 0x07, "c": 0x08, "v": 0x09, "b": 0x0B, "q": 0x0C,
        "w": 0x0D, "e": 0x0E, "r": 0x0F, "y": 0x10, "t": 0x11, "o": 0x1F,
        "u": 0x20, "i": 0x22, "p": 0x23, "l": 0x25, "j": 0x26, "k": 0x28,
        "n": 0x2D, "m": 0x2E,
        // Digits
        "1": 0x12, "2": 0x13, "3": 0x14, "4": 0x15, "6": 0x16, "5": 0x17,
        "9": 0x19, "7": 0x1A, "8": 0x1C, "0": 0x1D,
        // Punctuation
        "=": 0x18, "equal": 0x18, "plus": 0x18,
        "-": 0x1B, "minus": 0x1B,
        "]": 0x1E, "[": 0x21, "'": 0x27, ";": 0x29, "\\": 0x2A,
        ",": 0x2B, "/": 0x2C, ".": 0x2F, "`": 0x32,
        // Special keys
        "return": 0x24, "enter": 0x24,
        "tab": 0x30,
        "space": 0x31, "spacebar": 0x31,
        "delete": 0x33, "backspace": 0x33,
        "escape": 0x35, "esc": 0x35,
        "forwarddelete": 0x75, "del": 0x75,
        "home": 0x73, "end": 0x77,
        "pageup": 0x74, "pagedown": 0x79,
        "left": 0x7B, "arrowleft": 0x7B,
        "right": 0x7C, "arrowright": 0x7C,
        "down": 0x7D, "arrowdown": 0x7D,
        "up": 0x7E, "arrowup": 0x7E,
        // Function keys
        "f1": 0x7A, "f2": 0x78, "f3": 0x63, "f4": 0x76, "f5": 0x60, "f6": 0x61,
        "f7": 0x62, "f8": 0x64, "f9": 0x65, "f10": 0x6D, "f11": 0x67, "f12": 0x6F,
    ]

    public static func modifier(for token: String) -> KeyModifiers? {
        switch token {
        case "cmd", "command", "meta", "super", "⌘": return .command
        case "shift", "⇧": return .shift
        case "opt", "option", "alt", "⌥": return .option
        case "ctrl", "control", "⌃": return .control
        default: return nil
        }
    }

    public static func parse(_ raw: String) throws -> KeyCombo {
        let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else {
            throw NSError(domain: "KeyMap", code: 1, userInfo: [NSLocalizedDescriptionKey: "Empty hotkey"])
        }
        // Support "cmd+shift+t" as well as single "+" key.
        let parts: [String]
        if cleaned == "+" {
            parts = ["+"]
        } else {
            parts = cleaned.split(separator: "+", omittingEmptySubsequences: false).map {
                $0.trimmingCharacters(in: .whitespaces).lowercased()
            }
        }

        var mods: KeyModifiers = []
        var keyToken: String?
        for p in parts {
            if p.isEmpty { continue }
            if let m = modifier(for: p) {
                mods.insert(m)
            } else if keyToken == nil {
                keyToken = p
            } else {
                throw NSError(
                    domain: "KeyMap",
                    code: 2,
                    userInfo: [NSLocalizedDescriptionKey: "Multiple non-modifier keys in hotkey: \(raw)"]
                )
            }
        }

        guard let key = keyToken, let code = keyCodes[key] else {
            throw NSError(
                domain: "KeyMap",
                code: 3,
                userInfo: [NSLocalizedDescriptionKey: "Unknown key in hotkey: \(raw)"]
            )
        }
        return KeyCombo(keyCode: code, modifiers: mods)
    }
}
